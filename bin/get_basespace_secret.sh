#!/usr/bin/env bash
# Print one key of a JSON key/value secret from AWS Secrets Manager (no trailing newline).
#
# Usage: get_basespace_secret.sh <secret_id> [key]      (key defaults to secret_id)
#
# Called inside the download task as  t=$(get_basespace_secret.sh BASESPACE_API_TOKEN)
# so the value stays in a shell variable and is never written to the task's
# .command.sh/.command.out in the work directory.
set -euo pipefail

id=${1}
key=${2:-$1}
export AWS_DEFAULT_REGION=${AWS_DEFAULT_REGION:-us-west-2}

# The basespace-cli container has no aws CLI of its own. On our Batch queues Nextflow
# mounts the host's CLI at /opt/aws-cli (aws.batch.cliPath, seen in .command.run);
# it is not on PATH. Use PATH first, then the known mount points.
AWS=$(command -v aws || true)
for candidate in /opt/aws-cli/bin/aws /home/ec2-user/miniconda/bin/aws; do
    if [ -z "$AWS" ] && [ -x "$candidate" ]; then
        AWS=$candidate
    fi
done
if [ -z "$AWS" ]; then
    echo "ERROR: aws CLI not found in the task container" >&2
    exit 1
fi

json=$("$AWS" secretsmanager get-secret-value --secret-id "$id" --query SecretString --output text) \
    || { echo "ERROR: could not read secret ${id}" >&2; exit 1; }

if command -v jq > /dev/null; then
    val=$(printf '%s' "$json" | jq -r --arg k "$key" '.[$k] // empty')
else
    val=$(printf '%s' "$json" | sed -n 's/.*"'"${key}"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
fi

if [ -z "$val" ]; then
    echo "ERROR: key ${key} not found in secret ${id}" >&2
    exit 1
fi
printf '%s' "$val"
