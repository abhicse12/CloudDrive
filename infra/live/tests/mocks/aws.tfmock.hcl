# Stand-in answers for the AWS provider, used by every *.tftest.hcl here: the tests need no
# AWS login, so they also run in CI for pull requests (which never get AWS access).
# Everything not listed gets a made-up value. A real `terraform plan` still runs locally
# before every apply.

mock_data "aws_caller_identity" {
  defaults = { account_id = "111111111111" }
}

# Policies must be valid JSON. The guard rails on policies only look at the ones written
# with jsonencode, which stay real.
mock_data "aws_iam_policy_document" {
  defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
}
