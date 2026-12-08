#!/usr/bin/env bash
# scripts/lib/destructive-commands-regex.sh
#
# Single source of truth for the "this command requires human approval"
# regex. Sourced by scripts/agent-precheck.sh, the PreToolUse Bash hook.
#
# The patterns are tuned to one stack (Terraform, Google Cloud, Kubernetes,
# Flux, GitHub). Add the destructive verbs of YOUR stack before relying on it.
#
# If you add a new destructive command pattern, edit ONLY this file.
#
# What's in the pattern:
#   - terraform apply / terraform destroy (and any tf-*.sh wrapper)
#   - terraform state rm  (decouples managed resources from state — next apply
#                          recreates them, functionally destructive)
#   - gcloud secrets versions add / destroy / disable / enable
#     (any secret-rotation operation, including the "create new version"
#     case which IS rotation, not just deletion)
#   - gsutil rm -r  /  gcloud storage rm --recursive
#                          (recursive object deletion in Google Cloud Storage)
#   - kubectl delete (any resource)
#   - flux delete (any resource)
#   - gcloud iam service-accounts delete
#   - gcloud iam roles delete
#   - gcloud projects remove-iam-policy-binding
#                          (revokes a principal's access across the whole project —
#                          higher blast radius than a single service-account delete)
#   - gh secret set / delete / remove
#                          (GitHub Actions secret rotation — the GitHub-side
#                          twin of the Secret Manager version operations above)
#   - rm -rf  (catch-all destructive; ONLY when scanning proposal/task text,
#             NOT when scanning Bash tool invocations — too noisy there)
#
# Three patterns are exported:
#   DESTRUCTIVE_COMMANDS_PATTERN       — used by the runtime Bash hook
#                                        (excludes `rm -rf` to avoid false
#                                        positives on developer cleanup)
#   DESTRUCTIVE_COMMANDS_PATTERN_DOCS  — used by the proposal/task scanner
#                                        (includes `rm -rf` because in a
#                                        proposal it almost always indicates
#                                        a destructive infra step)
#   DESTRUCTIVE_COMMANDS_PATTERN_UNATTENDED
#                                      — ADDITIONALLY applied by the runtime
#                                        Bash hook when UNATTENDED_RUN=1 (the
#                                        unattended agent loops; design
#                                        note C1). Exfiltration and
#                                        history-rewriting verbs an unattended
#                                        agent never needs:
#                                          - curl / wget at command position
#                                            (start of a line, after one of
#                                            ; & | ( ` $( , or after a wrapper
#                                            such as sudo/env/xargs/time),
#                                            including an absolute path like
#                                            /usr/bin/curl. Command position,
#                                            not "anywhere", so a PR body or
#                                            commit message that merely
#                                            mentions curl still passes.
#                                          - every `gh secret` verb (list too)
#                                          - git push with --force*, -f, -d,
#                                            --delete, --mirror, --prune, a
#                                            `+ref` (force) or a bare `:ref`
#                                            (delete) refspec — the forms the
#                                            CLI's prefix deny rules cannot
#                                            express once a remote or branch
#                                            precedes the flag.
#                                        Interactive sessions are NOT subject to
#                                        it: people probe localhost with
#                                        curl and force-push their own
#                                        branches.
#
# All three are POSIX ERE (extended regex), suitable for `grep -E` / `awk`.

export DESTRUCTIVE_COMMANDS_PATTERN='((terraform|tf-[A-Za-z0-9_-]+\.sh)[[:space:]]+(apply|destroy)|terraform[[:space:]]+state[[:space:]]+rm|gcloud[[:space:]]+secrets[[:space:]]+versions[[:space:]]+(add|destroy|disable|enable)|gsutil[[:space:]]+rm[[:space:]]+-r|gcloud[[:space:]]+storage[[:space:]]+rm[[:space:]]+.*--recursive|kubectl[[:space:]]+delete|flux[[:space:]]+delete|gcloud[[:space:]]+iam[[:space:]]+service-accounts[[:space:]]+delete|gcloud[[:space:]]+iam[[:space:]]+roles[[:space:]]+delete|gcloud[[:space:]]+projects[[:space:]]+remove-iam-policy-binding|gh[[:space:]]+secret[[:space:]]+(set|delete|remove))'

export DESTRUCTIVE_COMMANDS_PATTERN_DOCS="${DESTRUCTIVE_COMMANDS_PATTERN%)}"'|rm[[:space:]]+-rf)'

# shellcheck disable=SC2016 # literal `$(` / backtick are regex text, not expansions
export DESTRUCTIVE_COMMANDS_PATTERN_UNATTENDED='((^|[;&|(`]|\$\()[[:space:]]*((sudo|env|command|exec|nohup|time|xargs|builtin)[[:space:]]+([^[:space:];&|]+[[:space:]]+)*)?([^[:space:];&|()`]*/)?(curl|wget)([[:space:]]|$)|gh[[:space:]]+secret([[:space:]]|$)|git([[:space:]]+(-C[[:space:]]+[^;&|[:space:]]+|-[^[:space:]]+))*[[:space:]]+push([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+(-[A-Za-z]*[fd][A-Za-z]*|--force[^[:space:]]*|--delete|--mirror|--prune|\+[^[:space:]]+|:[^[:space:]]*)([[:space:]]|$))'
