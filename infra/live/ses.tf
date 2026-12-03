# Amazon SES sender identity: a single verified email address (no custom domain yet).
#
# Creating it makes AWS send a verification link to that address; sending works only
# after the link is clicked. The account is in the SES sandbox, so recipients must be
# verified identities too (this address is both sender and test recipient).
#
# The address itself lives in the gitignored terraform.tfvars, never in the repo.

resource "aws_sesv2_email_identity" "sender" {
  email_identity = var.ses_sender_email
}
