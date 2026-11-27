#!/usr/bin/env bash
# IT 3007 Lab 8 - deploy lab08/template.yaml as the stack "lab08" and list
# the resources in it. Run it from the root of your repository with:
#   bash lab08/deploy.sh
# Do not add --endpoint-url: AWS_ENDPOINT_URL decides where it runs.
set -euo pipefail
export AWS_PAGER=""

# Part 1: deploy the template, then list the resources in the stack
GITHUB_USER="ibecir"
aws cloudformation deploy --stack-name lab08 \
  --template-file lab08/template.yaml \
  --parameter-overrides Username="$GITHUB_USER" \
  --no-fail-on-empty-changeset
aws cloudformation list-stack-resources --stack-name lab08 \
  --query "StackResourceSummaries[].[LogicalResourceId,ResourceType]" \
  --output table
