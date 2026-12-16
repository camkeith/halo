output "bucket_name" {
  description = "The private bucket that holds the built site (make site-deploy syncs to it)."
  value       = aws_s3_bucket.site.bucket
}

output "distribution_id" {
  description = "The CloudFront distribution that make site-deploy invalidates."
  value       = aws_cloudfront_distribution.site.id
}

output "distribution_domain" {
  description = "The CloudFront domain; make site-deploy builds with SITE_URL set to it."
  value       = aws_cloudfront_distribution.site.domain_name
}
