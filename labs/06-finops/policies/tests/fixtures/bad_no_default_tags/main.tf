# Example for the Lab 6 tag rule: FAIL: provider has no default_tags block
# Never applied: no backend, scanned only by Checkov (see ../../test_required_tags.py).
provider "aws" {
  region = "us-east-2"
}
