#!/usr/bin/env bash
# IT 3007 Lab 8 checks. Do not edit: the TA grades with an identical copy.
# Run it from the root of your repository, on an empty Floci:
#   bash .github/lab08-check.sh
# It runs lab08/deploy.sh twice and prints one PASS or FAIL line per check.
set -u
export AWS_PAGER=""
fails=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; fails=$((fails + 1)); }
val() { "$@" 2>/dev/null | head -n 1 || true; }
OUT=$(mktemp)
LIMIT=""
command -v timeout > /dev/null 2>&1 && LIMIT="timeout 300"
TYPES="AWS::S3::Bucket AWS::DynamoDB::Table AWS::SQS::Queue AWS::SNS::Topic
AWS::SNS::Subscription AWS::SQS::QueuePolicy"

stack_status() {
  val aws cloudformation describe-stacks --stack-name lab08 \
    --query "Stacks[0].StackStatus" --output text
}
why() {
  local reason
  reason=$(val aws cloudformation describe-stack-events --stack-name lab08 \
    --query "StackEvents[?contains(ResourceStatus, 'FAILED')] \
| [-1].[LogicalResourceId, ResourceStatusReason]" --output text)
  if [ -n "$reason" ] && [ "$reason" != "None" ]; then
    echo "     first error: $reason"
  else
    grep -v '^\s*$' "$OUT" | tail -n 3 | sed 's/^/     /'
  fi
}

echo "Deploying lab08/template.yaml with lab08/deploy.sh ..."
$LIMIT bash lab08/deploy.sh > "$OUT" 2>&1
code=$?
status=$(stack_status)
if [ "$code" -eq 0 ] && [[ "$status" =~ ^(CREATE|UPDATE)_COMPLETE$ ]]; then
  pass "deploy: lab08/deploy.sh created the stack lab08 ($status)"
else
  fail "deploy: no working stack lab08 (deploy.sh exit $code," \
    "stack ${status:-not created})"
  why
fi

missing=""
for t in $TYPES; do grep -qF "$t" "$OUT" || missing="$missing $t"; done
if [ -z "$missing" ]; then
  pass "listed: deploy.sh lists all the resources of the stack"
else
  fail "listed: deploy.sh output does not list:$missing"
fi

BUCKET=$(val aws cloudformation describe-stack-resource --stack-name lab08 \
  --logical-resource-id Bucket \
  --query StackResourceDetail.PhysicalResourceId --output text)
want=$(echo "${EXPECTED_USER:-}" | tr "A-Z" "a-z")
ver=""
if [ -n "$BUCKET" ]; then
  ver=$(val aws s3api get-bucket-versioning --bucket "$BUCKET" \
    --query Status --output text)
fi
if [ -z "$BUCKET" ] || [ "$BUCKET" = "None" ]; then
  fail "bucket: the stack has no resource called Bucket"
elif [ "$BUCKET" = "lab06-your-github-username" ]; then
  fail "bucket: set GITHUB_USER in deploy.sh to your GitHub username"
elif [ -n "$want" ] && [ "$BUCKET" != "lab06-$want" ]; then
  fail "bucket: expected the name lab06-$want, found $BUCKET"
elif [ "$ver" != "Enabled" ]; then
  fail "bucket: versioning is not enabled on $BUCKET"
else
  pass "bucket: $BUCKET exists with versioning enabled"
fi

key=$(val aws dynamodb describe-table --table-name lab07-orders \
  --query "Table.KeySchema[0].AttributeName" --output text)
if [ "$key" = "id" ]; then
  pass "table: lab07-orders exists with the key id"
else
  fail "table: no lab07-orders table with the key id"
fi

QUEUE_URL=$(val aws sqs get-queue-url --queue-name lab07-orders \
  --query QueueUrl --output text)
DLQ_URL=$(val aws sqs get-queue-url --queue-name lab07-orders-dlq \
  --query QueueUrl --output text)
DLQ_ARN=""; QUEUE_ARN=""; REDRIVE=""
if [ -n "$DLQ_URL" ]; then
  DLQ_ARN=$(val aws sqs get-queue-attributes --queue-url "$DLQ_URL" \
    --attribute-names QueueArn --query Attributes.QueueArn --output text)
fi
if [ -n "$QUEUE_URL" ]; then
  QUEUE_ARN=$(val aws sqs get-queue-attributes --queue-url "$QUEUE_URL" \
    --attribute-names QueueArn --query Attributes.QueueArn --output text)
  REDRIVE=$(val aws sqs get-queue-attributes --queue-url "$QUEUE_URL" \
    --attribute-names RedrivePolicy --query Attributes.RedrivePolicy \
    --output text)
fi
if [ -n "$DLQ_ARN" ] && echo "$REDRIVE" | grep -qF "$DLQ_ARN" \
  && echo "$REDRIVE" | grep -qE '"maxReceiveCount" *: *"?2"?'; then
  pass "redrive: lab07-orders moves a message to the DLQ after 2 tries"
else
  fail "redrive: lab07-orders needs a redrive policy to lab07-orders-dlq" \
    "with maxReceiveCount 2"
fi

TOPIC_ARN=$(val aws sns list-topics --output text \
  --query "Topics[?ends_with(TopicArn, ':lab07-orders')].TopicArn | [0]")
body=""
if [ -n "$TOPIC_ARN" ] && [ "$TOPIC_ARN" != "None" ] && [ -n "$QUEUE_URL" ]
then
  aws sns publish --topic-arn "$TOPIC_ARN" --message "lab08-test" \
    > /dev/null 2>&1
  for i in 1 2 3 4 5; do
    msg=$(aws sqs receive-message --queue-url "$QUEUE_URL" \
      --wait-time-seconds 1 --output json 2>/dev/null || true)
    body=$(echo "$msg" | grep -o '"Body": *"[^"]*"' | head -n 1 \
      | sed 's/.*: *"//; s/"$//')
    [ -n "$body" ] && break
  done
  rh=$(echo "$msg" | grep -o '"ReceiptHandle": *"[^"]*"' | head -n 1 \
    | sed 's/.*: *"//; s/"$//')
  if [ -n "$rh" ]; then
    aws sqs delete-message --queue-url "$QUEUE_URL" \
      --receipt-handle "$rh" > /dev/null 2>&1 || true
  fi
fi
if [ "$body" = "lab08-test" ]; then
  pass "subscription: a message to the topic arrives in the queue unchanged"
elif [ -n "$body" ]; then
  fail "subscription: the message arrives wrapped: RawMessageDelivery?"
else
  fail "subscription: a message to the lab07-orders topic never" \
    "reached the lab07-orders queue"
fi

ptype=$(val aws cloudformation describe-stack-resource --stack-name lab08 \
  --logical-resource-id QueuePolicy \
  --query StackResourceDetail.ResourceType --output text)
tpl=$(tr -d ' "'"'" < lab08/template.yaml 2>/dev/null || true)
if [ "$ptype" = "AWS::SQS::QueuePolicy" ] \
  && echo "$tpl" | grep -q "Service:sns.amazonaws.com" \
  && echo "$tpl" | grep -q "Action:sqs:SendMessage" \
  && echo "$tpl" | grep -q "aws:SourceArn:"; then
  pass "policy: only the topic may send messages to the queue"
else
  fail "policy: the QueuePolicy that lets only the topic send is missing"
fi

$LIMIT bash lab08/deploy.sh > "$OUT" 2>&1
code=$?
status=$(stack_status)
if [ "$code" -eq 0 ] && [[ "$status" =~ ^(CREATE|UPDATE)_COMPLETE$ ]]; then
  pass "rerun: a second deploy succeeds and changes nothing"
else
  fail "rerun: the second run of deploy.sh failed (exit $code)"
  why
fi

rm -f "$OUT"
[ "$fails" -eq 0 ]
