# Week 4 - CloudTrail management-events trail.
#
# The EventBridge rule in week4-monitoring.tf watches for security-group,
# NACL, route-table, flow-log and traffic-mirror changes delivered by
# CloudTrail. EventBridge only receives those events when a TRAIL exists;
# the account-level event history that appears in the console is NOT enough.
#
# This trail writes to the shared logs S3 bucket (cloudtrail/ prefix) and
# validates log-file integrity so tampering is detectable.
#
# Toggle: set enable_cloudtrail = false in terraform.tfvars to skip.

resource "aws_cloudtrail" "main" {
  count = var.enable_cloudtrail ? 1 : 0

  name                          = "${local.name}-trail"
  s3_bucket_name                = aws_s3_bucket.logs.id
  s3_key_prefix                 = "cloudtrail"
  include_global_service_events = true
  is_multi_region_trail         = false
  enable_log_file_validation    = true

  event_selector {
    read_write_type           = "All"
    include_management_events = true

    # Exclude S3 data events (high volume, high cost); management events
    # are what EventBridge needs for SG / NACL / route changes.
    data_resource {
      type   = "AWS::S3::Object"
      values = []
    }
  }

  tags = {
    Name = "${local.name}-trail"
  }

  # The bucket policy must exist before CloudTrail tries to validate it.
  depends_on = [aws_s3_bucket_policy.logs]
}
