# CloudFront: the ONE public entry point, with free HTTPS on https://<id>.cloudfront.net.
#
#   /api/*  → internal ALB through a VPC origin (never cached; cookies + headers forwarded)
#   /s/*    → React app, sent with Referrer-Policy: no-referrer (share tokens are in the URL)
#   /*      → React app from the private SPA bucket (Origin Access Control)
#
# The app and the API share one origin, so cookies stay first-party and the browser needs
# no CORS for the API.
#
# Cost: always-free tier of 1 TB transfer, 10M requests and 2M function invocations per
# month, far above our use. VPC origins are free. Access logs stay off: they would record
# share tokens (§0.6).

locals {
  app_url = "https://${aws_cloudfront_distribution.main.domain_name}"

  # The host in the S3 SDK's pre-signed URLs (virtual-hosted style, regional endpoint).
  files_origin = "https://${local.files_bucket}.s3.${var.region}.amazonaws.com"

  # client/index.html has one inline script (applies dark mode before the first paint).
  # CSP allows exactly that script by its hash, computed from the source file, so a change
  # to the script updates the policy with the next apply. (Vite copies it unchanged into
  # the build; checked in the 9a step.)
  theme_script_hash = "sha256-${base64sha256(regex("(?s)<script>(.*?)</script>", file("${path.module}/../../client/index.html"))[0])}"

  content_security_policy = join("; ", [
    "default-src 'self'",
    "script-src 'self' '${local.theme_script_hash}'",
    "style-src 'self'",
    "img-src 'self' data: blob: ${local.files_origin}",
    "media-src 'self' blob: ${local.files_origin}",
    "frame-src ${local.files_origin}", # PDF/text preview in an <iframe> from a signed URL
    "connect-src 'self' ${local.files_origin}",
    "font-src 'self'",
    "object-src 'none'",
    "base-uri 'self'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ])

  # Same security headers for every page; only the Referrer-Policy differs.
  page_header_policies = {
    app   = "strict-origin-when-cross-origin"
    share = "no-referrer" # /s/<token>: never send the token to another site
  }
}

data "aws_cloudfront_cache_policy" "caching_disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_cache_policy" "caching_optimized" {
  name = "Managed-CachingOptimized"
}

# Everything the viewer sent (cookies, Origin, CSRF header, query string) except Host:
# the ALB gets its own name as Host.
data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

resource "aws_cloudfront_vpc_origin" "api" {
  vpc_origin_endpoint_config {
    name                   = "clouddrive-${var.environment}-api"
    arn                    = aws_lb.api.arn
    http_port              = 80
    https_port             = 443
    origin_protocol_policy = "http-only"

    origin_ssl_protocols {
      items    = ["TLSv1.2"]
      quantity = 1
    }
  }
}

resource "aws_cloudfront_origin_access_control" "spa" {
  name                              = "clouddrive-${var.environment}-spa"
  description                       = "CloudFront reads the React app from its private bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "spa_routing" {
  name    = "clouddrive-${var.environment}-spa-routing"
  runtime = "cloudfront-js-2.0"
  comment = "App routes (no file extension) are served by index.html"
  publish = true
  code    = file("${path.module}/functions/spa-routing.js")
}

resource "aws_cloudfront_response_headers_policy" "pages" {
  for_each = local.page_header_policies

  name    = "clouddrive-${var.environment}-${each.key}"
  comment = "CloudDrive pages: HSTS, nosniff, no framing, Referrer-Policy ${each.value}, CSP"

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = true
      override                   = true
    }
    content_type_options {
      override = true
    }
    frame_options {
      frame_option = "DENY"
      override     = true
    }
    referrer_policy {
      referrer_policy = each.value
      override        = true
    }
    # ENFORCED. It ran as Content-Security-Policy-Report-Only first; the browser
    # end-to-end check (Step 9d) showed no violations after Zod went jitless
    # (client/src/zodConfig.js). A new violation now BLOCKS the resource: check the
    # browser console after changing index.html, previews or third-party code.
    content_security_policy {
      content_security_policy = local.content_security_policy
      override                = true
    }
  }
}

resource "aws_cloudfront_distribution" "main" {
  enabled             = true
  comment             = "CloudDrive ${var.environment}"
  default_root_object = "index.html"
  # NOT http2and3: over HTTP/3, CloudFront never delivered a response that the origin sent
  # BEFORE it had read the whole request body (an early 401/403/413/429 on an upload). The
  # browser sent the body to 100% and then waited forever. Same request over HTTP/2: the
  # 401 arrives in ~100 ms. Reproduced 2026-12-11 with headless Chrome (300 KB upload).
  http_version    = "http2"
  is_ipv6_enabled = true
  # North America, Europe, Asia (incl. India), Middle East, Africa; skips the priciest edges.
  price_class = "PriceClass_200"

  origin {
    origin_id                = "spa"
    domain_name              = aws_s3_bucket.spa.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.spa.id
  }

  origin {
    origin_id   = "api"
    domain_name = aws_lb.api.dns_name

    vpc_origin_config {
      vpc_origin_id            = aws_cloudfront_vpc_origin.api.id
      origin_read_timeout      = 60 # seconds to wait for the API's response (large uploads)
      origin_keepalive_timeout = 5
    }
  }

  # The React app.
  default_cache_behavior {
    target_origin_id           = "spa"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.caching_optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.pages["app"].id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.spa_routing.arn
    }
  }

  # The API: never cached, every method, everything the viewer sent except Host.
  # https-only (not redirect): a redirected POST would arrive as a GET.
  ordered_cache_behavior {
    path_pattern             = "/api/*"
    target_origin_id         = "api"
    viewer_protocol_policy   = "https-only"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.caching_disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id
  }

  # Public share pages: the app, with no-referrer.
  ordered_cache_behavior {
    path_pattern               = "/s/*"
    target_origin_id           = "spa"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.caching_optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.pages["share"].id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.spa_routing.arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # The free *.cloudfront.net certificate. (Its minimum TLS version can't be raised; a
  # custom domain with an ACM certificate allows TLSv1.2_2021.)
  viewer_certificate {
    cloudfront_default_certificate = true
  }
}
