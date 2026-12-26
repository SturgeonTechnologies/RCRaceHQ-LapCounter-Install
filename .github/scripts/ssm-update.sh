#!/usr/bin/env bash
# Re-run install.sh on every lap counter tagged Role=lapcounter through AWS
# Systems Manager (document RCRaceHQ-LapCounter-Update), wait for it, and print
# each Pi's output. Fails if any Pi fails or none is found.
#
#   TAG=current INSTALL_REF=main FORCE=no .github/scripts/ssm-update.sh
#
# Needs AWS credentials (the rcracehq-lapcounter-ssm-deploy role) and AWS_REGION.
# A copy of this script lives in RCRaceHQ-LapCounter (.github/scripts/); keep
# them the same.
set -Eeuo pipefail

: "${AWS_REGION:?AWS_REGION is not set}"
DOC=${SSM_DOCUMENT:-RCRaceHQ-LapCounter-Update}
TAG=${TAG:-current}
INSTALL_REF=${INSTALL_REF:-main}
FORCE=${FORCE:-no}
WAIT_S=${WAIT_S:-2400}
SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/null}

params=$(jq -nc --arg t "$TAG" --arg r "$INSTALL_REF" --arg f "$FORCE" \
  '{Tag: [$t], InstallRef: [$r], Force: [$f]}')

echo "Updating lap counters: Tag=$TAG InstallRef=$INSTALL_REF Force=$FORCE"
cid=$(aws ssm send-command \
  --document-name "$DOC" \
  --targets Key=tag:Role,Values=lapcounter \
  --parameters "$params" \
  --max-concurrency 1 --max-errors 0 \
  --timeout-seconds 600 \
  --comment "GitHub ${GITHUB_REPOSITORY:-local} ${GITHUB_SHA:0:7} run ${GITHUB_RUN_ID:-}" \
  --query Command.CommandId --output text)
echo "Command $cid"

deadline=$((SECONDS + WAIT_S))
while :; do
  read -r status targets < <(aws ssm list-commands --command-id "$cid" \
    --query 'Commands[0].[Status,TargetCount]' --output text)
  case $status in
    Pending|InProgress|Cancelling) ;;
    *) break ;;
  esac
  (( SECONDS < deadline )) || { echo "::error::Timed out waiting for $cid ($status)"; exit 1; }
  sleep 15
done

if [[ $targets == 0 ]]; then
  echo "::error::No lap counter is tagged Role=lapcounter (or none is registered). See README: Remote updates."
  exit 1
fi

failed=0
{
  echo "### Lap counter update ($status)"
  echo "Tag \`$TAG\`, installer \`$INSTALL_REF\`, force \`$FORCE\`, command \`$cid\`"
} >>"$SUMMARY"

mapfile -t ids < <(aws ssm list-command-invocations --command-id "$cid" \
  --query 'CommandInvocations[].InstanceId' --output text | tr '\t' '\n' | grep . || true)
for id in "${ids[@]}"; do
  inv=$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" --output json)
  st=$(jq -r .Status <<<"$inv")
  echo "::group::$id: $st"
  jq -r '.StandardOutputContent' <<<"$inv"
  err=$(jq -r '.StandardErrorContent' <<<"$inv")
  [[ -z $err ]] || { echo "--- stderr ---"; echo "$err"; }
  echo "::endgroup::"
  echo "- \`$id\`: **$st**" >>"$SUMMARY"
  if [[ $st != Success ]]; then
    failed=1
    echo "::error::$id: $st. $(grep -m1 '✗' <<<"$err$(jq -r '.StandardOutputContent' <<<"$inv")" || true)"
  fi
done

if [[ ${#ids[@]} -eq 0 ]]; then
  echo "::error::Command $cid ended $status with no lap counter output (is the Pi online?)"
  exit 1
fi
exit $failed
