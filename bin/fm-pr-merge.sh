#!/usr/bin/env bash
# Merge a task's PR or MR after recording pr= and any available pr_head= through
# bin/fm-pr-check.sh, so teardown can verify landed work after squash merges.
# The full canonical URL is parsed by bin/fm-pr-lib.sh. A GitHub pull request is
# addressed through gh by the derived owner and repository on the derived host,
# exported as GH_HOST for the whole run, which is github.com or a GitHub
# Enterprise host this home names in config/github-hosts; a GitLab merge
# request is addressed through glab by the project URL rebuilt from the parsed
# host and path, so any instance works and no host is hardcoded; a Forgejo
# pull request is addressed through tea by the derived owner and repository
# plus a "tea login" resolved fresh from the parsed host on every run. A Gerrit
# change is refused outright: that adapter is read-only, and the refusal at the
# parse below owns why.
#
# Usage:
#   fm-pr-merge.sh <task-id> <pr-url> [--attended-override] [--update-branch]
#     [--expected-head <full-sha>]
#     [--allow-red <check>] [--allow-missing <check>] [--allow-no-pipeline]
#     [--allow-watch <home>/<watch-id>]
#     [-- <forge merge flags>]
#   fm-pr-merge.sh --no-task <pr-url> --expected-head <full-sha> [-- --squash | --merge]
#   fm-pr-merge.sh -h | --help
#
# Merge method on GitHub defaults to --squash when the caller passes none of
# --squash, --merge, --rebase, or --method after the optional -- separator.
# With the opt-in config/pr-squash-summary presence flag, a GitHub squash merge
# whose caller passed no subject or body takes the PR title and the body's
# "## What Changed" section as its commit text; github_add_squash_summary owns it.
# On Forgejo the merge style defaults to the repository's own
# default_merge_style, read live, and a merge is refused when it cannot be read.
# A GitHub merge is refused unless every pre-merge condition holds, each read
# live at merge time rather than taken from recorded metadata: the pull request
# is open, not a draft, mergeable, free of conflicts, every unwaived check
# is green at the exact current head commit, where github_checks_not_green below
# owns what makes a check green and judges each one by its current run, and
# every unwaived check the forge requires for the base branch has reported at
# that head. When mergeable is the only failing condition and reads UNKNOWN,
# meaning GitHub has not finished recomputing it, the caller re-reads and
# re-checks every condition after a short bounded wait instead of refusing;
# once that bound is spent it reports mergeability still pending rather than
# unmergeable, with the same nonzero exit as any other refusal.
# A required check that never reported is absent from the checks
# list rather than red, so github_read_required_contexts (bin/fm-pr-lib.sh) reads the
# required set from classic branch protection and active rulesets. Check-run
# requirements retain their producer app binding: a same-named check run from another app cannot
# satisfy them, and a duplicate name-only entry cannot weaken that binding.
# Unbound requirements match by name. A bound requirement reported as a check
# run also needs a matching producer in the check-runs read at the verified
# head, while one reported as a commit status matches by name, because the
# status carries no app id to compare. Status-creator app binding is not verified
# here, so an attended --attended-override -- --admin merge can bypass that
# protection without a missing-check waiver when a same-named status reported.
# An unreadable producer read still refuses.
# Successfully read requirements remain checked even if another
# source fails, so known missing checks and all read errors are reported together.
# github_branch_rules_unavailable_on_plan owns the narrow plan-unavailable
# exception; every other unreadable required source refuses.
# Every failing condition is reported, not just the first.
# The verified head is then passed to gh as
# --match-head-commit, so a push that lands between that read and the merge
# fails the merge instead of landing commits nothing verified.
# An optional --expected-head <full-sha> pins the commit the caller already
# reviewed. It must be one full lowercase hex commit of 40 or 64 characters,
# given once as its own argument. The initial live head must equal it or the
# request is refused before any forge write. The forge head match receives that same
# supplied value on GitHub, GitLab, and Forgejo. A later preflight in this run
# does not replace it with a newly read head. Omitting the flag keeps the
# previous behavior: the live head read at verification is the matched value.
# Reading that state needs gh and jq, and either one absent stops the merge before any
# state is recorded. An attended --allow-red <check-name> may be passed once,
# with the name as a separate argument; it waives only checks with that exact
# name, still requires every other check green, and still binds the head. Its
# twin, an attended --allow-missing <check-name>, follows the same rules for one
# required check that has not reported: it waives only that exact name, still
# requires every other required check to have reported and every check to be
# green unless separately waived by --allow-red. It matches the required
# context name even for an app-bound requirement, and never waives an unreadable
# required source or producer read. Both follow
# the ATTENDED-ONLY rule below, and neither
# applies on GitLab, where a merge already requires the head pipeline to have
# succeeded, or on Forgejo, where a merge already requires the head's combined
# commit status to have succeeded. After gh returns success, GitHub's live
# state is read back and
# accepted only when the pull request is merged or in the merge queue. gh's
# GraphQL API supplies that queue-aware read; when that read fails, gh-axi's
# own view still proves a landed merge, and every outcome it cannot prove
# refuses, reporting the failed gh read and naming both failed reads when the
# gh-axi view could not prove the outcome either.
# A source-branch update is only a substep of an already-authorized merge
# request: fm-pr-merge resolves the merge authority, passes the captain-hold
# check and full live preflight, then re-resolves authority under the merge
# locks before it updates. This helper has no standalone branch-update path;
# any refused pre-update guard stops before the update.
# Updating a green BEHIND GitHub PR requires explicit --update-branch consent on the
# authorized merge request; without it, refusal leaves the source branch alone.
# Consent includes retaining the update if checks on the new head later fail.
# With that opt-in, any merge method may update the branch.
# A supplied --expected-head remains pinned through the update: the source
# branch may advance under explicit consent, but merging that new head needs
# a new authorized request naming it as the expected head.
# The REST update is bound to the verified old head with expected_head_sha;
# a concurrent push refuses the update without changing that replacement head,
# and this request never retries against the newly observed head.
# An accepted update uses GitHub's merge-commit default. Under the merge and
# away locks, a shared polling budget (15 seconds by default) covers waiting for
# the new head to appear, recording it, and waiting for its checks and a transient
# UNKNOWN mergeable state to settle. Every poll repeats the full preflight,
# even before the updated head appears. A draft, closed PR, conflict, unreadable
# required-check source or producer, or any other non-transient refusal stops
# the wait immediately, even while checks are pending or missing. Any unwaived
# failed check also refuses immediately. These refusals release both locks and
# report the actual reason without advice to retry once checks pass. Only an
# unseen updated head, unsettled checks, or UNKNOWN mergeability are awaited.
# If that budget expires, the helper stops without merging and says to run
# the merge again once checks pass.
# If the pull request remains open and the base branch has an effective
# merge_queue rule, an attended refusal names the queue's configured merge
# method and exact --attended-override -- --auto --<method> retry flags. While
# the away-posture record exists, asynchronous merge requests are refused and
# queue retry flags are not offered because they would outlive away authority.
# An attended caller that already passed the configured method with --auto is
# told instead that the accepted request has not entered the queue and its queue
# state has to be re-checked.
# No method is selected for the caller in any case. A rules response that names
# no queue rule, one that could not be read, rules that disagree, and a method
# this script does not recognise are four distinct outcomes and are reported
# apart, because each one leaves the operator somewhere different.
# A caller-requested --auto that leaves the pull request neither merged nor
# queued is refused the same way and says auto-merge was armed with nothing
# landed or queued yet, or, when the merge command itself failed, that auto-merge
# was only requested; both are read from the caller's own arguments rather than
# from the forge's prose.
# Every refusal that follows a merge command which returned success quotes that
# command's own output, marked as the forge's text and kept apart from this
# script's verdict, including the refusal for an outcome that cannot be read;
# a merge command that failed keeps its original error surfaced raw and first.
# GitLab adds no method flag at all: its merge method is the project's own
# setting, which the merge API applies, and imposing squash there would override
# that convention rather than mirror the GitHub default.
#
# A GitLab merge is refused unless every pre-merge condition holds, each read
# live at merge time rather than taken from recorded metadata: the merge request
# is open, detailed_merge_status is mergeable, has_conflicts is false,
# blocking_discussions_resolved is true, and the head pipeline succeeded at the
# exact current head commit. Every failing condition is reported, not just the
# first. An attended --allow-no-pipeline, for a repository that deliberately
# runs no merge request pipeline, waives only the pipeline condition and only
# when GitLab reports head_pipeline as present and null: a failed, running,
# canceled, or stale pipeline still refuses, every other condition still
# holds, and a project that requires a pipeline to succeed still refuses
# through detailed_merge_status. It follows the ATTENDED-ONLY rule below and is
# refused on any forge other than GitLab. The verified head is then passed
# to glab as --sha, so a push that lands between that read and the merge fails
# the merge instead of landing commits nothing verified. A recorded pr_head that disagrees with the live head is
# reported rather than trusted, because a rebase moves the head and leaves the
# recorded value stale. Reading that state needs glab and jq, and either one
# absent stops the merge before any state is recorded.
#
# A Forgejo merge is refused unless every pre-merge condition holds, each read
# live at merge time: the pull request is open, not a draft, mergeable is
# true, and the combined commit status at the exact current head, read across
# every status page, is success (an unconfigured status, reported as "none",
# refuses rather than being treated as nothing to check, the same reading
# GitLab's null head_pipeline gets above). Every
# failing condition is reported, not just the first. tea exposes no head-
# binding flag on its own merge subcommand, so the verified head is instead
# passed as head_commit_id to a direct call against Forgejo/Gitea's REST API
# (through "tea api"), which rejects a mismatched value with "head out of
# date" - verified against a real instance, along with every claim below about
# tea's and the API's exact behavior. Also unlike gh and glab, that API call
# reports an HTTP-level failure with exit status 0, so the merge is never
# judged by its own exit status: only a follow-up read confirming merged=true
# counts as landed. tea addresses a repository by owner/repository slug only;
# the host comes from a named "tea login" rather than the URL the way gh and
# glab take one, so the login registered for the parsed host is re-resolved
# fresh at merge time (bin/fm-pr-check.sh already required one at arm time,
# but a login can be renamed or removed afterwards). Reading and merging both
# need tea and jq, and either one absent stops the merge before any state is
# recorded. Forgejo has no merge-queue or scheduled-merge concept, so unlike
# GitHub and GitLab there is no away-mode async/queued case to detect: every
# accepted Forgejo merge here is immediate, and any caller-passed extra
# argument beyond a merge method is refused rather than silently dropped,
# because there is no established translation from a gh/glab-style flag into
# a Forgejo API field yet.
#
# Before either forge merge, the task's existing per-task control lock
# serializes the captain-hold check through the forge command. A still-held or
# unreadable row refuses before that command, so a captain approval must be
# recorded as an `answer --release` before this entrypoint is invoked. While
# an away record exists (a quiet-mode record is a present captain, so its
# merges stay attended: bin/fm-afk-contract.sh mode) any green merge may
# proceed under away authority:
# the record's presence is the whole mechanical fact, and which merge the
# captain's away words meant is the supervision session's reading
# (bin/fm-branch-prompt.sh "Postures"). An unreadable record refuses rather
# than being skipped, neither posture releases a captain hold, and away
# authority lapses when the record is archived.
# The authority read and synchronous forge command share the away record's
# cross-subsystem lock, which bin/fm-afk-contract.sh owns, closing the common
# live-owner TOCTOU; failure to take it refuses before the forge call. Async and
# queued paths are refused while away. Three confused-agent-grade limitations are
# accepted rather than hidden: queue or base changes after GitHub's preflight can
# still enqueue, killing this shell can orphan a forge child after stale-lock
# recovery, and the top home's record, which the ATTENDED-ONLY rule below reads,
# is not locked, so a captain who goes away there in the seconds between that
# read and the forge command is not seen.
# docs/architecture.md owns those away-merge limits, while
# docs/captain-hold-lifecycle.md owns the separate merge-to-cleanup residual.
# A failed forge command releases the lock after it returns. A successful one
# retains the lock until the accepted merge authority is persisted against the
# still-matching task metadata.
#
# STANDING WATCHES. A watch is a record in a home's data/watches/ that names a
# change which has to be read (bin/fm-watches-lib.sh owns the record, the search
# for the homes and the comparison). A merge is refused while a watch of any home
# on this machine covers the pull request and the home that keeps the watch has
# not cleared the exact head that is to be merged. That is decided from the
# watch's triggers and clears and from the pull request's own list of changed
# files, never from a hit that the periodic check did or did not write down.
# The records are read after the captain-hold check, the forge is asked after the
# live checks, and again for the head that a branch update made. Without a record
# about this repository and branch, or this pull request, the forge is asked
# nothing more. A home, a record or a list of files that cannot be read in full
# refuses, whatever the merge is about, and no flag waives that. A home on another
# machine cannot be read from here, and one line names it. A cleared head is
# pinned as --expected-head pins one, so --update-branch ends in a refusal and the
# new head needs a new clear. --auto is refused wherever a watch covers the branch
# or names the pull request, because an armed merge can land a later commit.
# config/watch-block-off in the top home, a regular file, switches all of this off,
# and each merge then says so. Only the captain's word creates it.
# --allow-watch <home>/<watch-id>, given once, lets one watch through for one
# merge; <home> is main or the secondmate's id. It is for a session in which the
# captain's own message names that pull request and that watch. Words that another
# firstmate passes on do not count: without such a message the captain types the
# command in that home's own window, or merges on GitHub. It is attended-only as
# below, so the top home's away record counts too. Before the forge gets a write,
# one line with the time, task, pull request, head and watch goes to this home's
# data/watch-overrides.jsonl; when that fails the merge is refused. The line says
# that the merge was allowed, not that it landed, and the watch stays open.
#
# EXPECTED CHECKS. An empty list of checks is green, so a merge right after a push
# would pass with nothing run when GitHub names no required check, as on a plan
# without branch protection. config/expected-checks in the top home of this machine
# names the checks that have to report, for every home here, with and without a
# task. One check a line: <host>/<owner>/<repo> <check name>, where the name is the
# rest of the line and may hold spaces. Blank lines and lines that start with # are
# skipped. Repositories are compared without regard to capitals, names exactly.
# Such a check is treated as a required one: when it has not reported at the
# verified head the merge is refused, and only --allow-missing waives it. Without
# the file, or a line for the repository, nothing changes. A file that is a link or
# no regular file, cannot be read or has a line of another form refuses every
# GitHub merge, and so does a top home that cannot be found.
#
# WITHOUT A TASK. --no-task stands in the place of the task id and merges a GitHub
# pull request that no task record names, such as one that a cloud session opened.
# The captain's word is needed for each such pull request, also for guybeju/myshape
# and the carry branch of guybeju/firstmate, where the standing word covers only
# what a home of the fleet opened. The reads that security is owed stay and come
# before the merge: workflow files, and what the topic board runs. This script can
# check neither the word nor the reads.
# --expected-head is required, because the word was given for one version. The
# forge gets --squash, the default, or --merge. --attended-override, every --allow-*
# option, --update-branch and any other forge flag are refused, and so are --auto,
# --admin and branch deletion.
# Beside every live check and standing watch, the merge is refused
#   - unless the captain is present (ATTENDED-ONLY below);
#   - unless the repository is the origin of a project registered in this home's
#     data/projects.md: of its clone under projects/, or of this home's own checkout
#     when the registry has a row with that folder's name. So a home without such a
#     row does not merge guybeju/firstmate this way. No other remote of a clone counts;
#   - when a task record of any home on this machine has it as its pr=, or that
#     task's status log reports it ready (fm_dod_reported_pr_url, as the
#     registration scan reads it): it merges under that task. A home on another
#     machine cannot be read from here, and one line names it;
#   - when an open backlog row that this home holds for the captain has its URL;
#   - when it comes from a fork.
# A record, home, registry or backlog that cannot be read refuses. Records and rows
# are searched for the pull request's URL, not for a bare number.
# Without any check the output says that no checks ran, and nothing is refused for
# it unless a check is required or expected.
# Before the forge gets a write, one line with the time, pull request, head, method
# and state of the checks goes to this home's data/merges-without-task.jsonl; when
# that fails nothing is merged. The line says that the merge was allowed, not that
# it landed. Nothing is recorded in state/, no merge poll is armed, and the outcome
# is not reported to a parent home. A lock in the top home's state/, named after the
# pull request, keeps two such runs apart for as long as they run.
#
# ATTENDED-ONLY. Seven ways to merge are for a captain who is present: --no-task,
# --allow-red, --allow-missing, --allow-no-pipeline, --allow-watch, GitHub --auto,
# and GitLab auto-merge, asked for by flag or already set on the merge request. They are
# refused while the away-posture record exists in this home or in the top home
# above it, and when that cannot be known: a record is damaged, a link, or
# otherwise unreadable, the parent binding is missing or broken, or a parent home
# is on another machine.
# fm_afk_contract_captain_present (bin/fm-afk-contract.sh) owns that answer. It is
# asked before the forge is, and again at the last read before the merge
# command. A merge that uses none of the seven never asks it: that one depends on
# this home's own record alone, as the paragraph above describes.
#
# Extra args must not include --repo or -R in any form, including a bundled
# short-option cluster such as -yR, because the repository comes only from the
# URL, nor --sha or --match-head-commit. The head match is the live read, or
# the supplied --expected-head when the caller passed one. An existing task-meta
# pr= must equal the requested canonical URL,
# unless that bound PR has already merged - proven by its recorded merge
# notification - in which case the task's next PR is accepted so several PRs
# from one task can each merge in turn; while the bound PR is still unmerged a
# different URL is refused. Auto-merge (--auto), a protection bypass
# (--admin), and branch
# deletion (--delete-branch, -d and short-flag clusters, and GitLab's
# --remove-source-branch) are refused by default; --attended-override, parsed
# before the optional -- separator, re-enables those forge flags for an
# explicit captain instruction and never skips the live green check, the
# away-record read, or a captain hold.
#
# Usage: fm-pr-merge.sh <task-id> <pr-url> [--attended-override] [--update-branch] [--expected-head <full-sha>] [--allow-red <check-name>] [--allow-missing <check-name>] [--allow-no-pipeline] [--allow-watch <home>/<watch-id>] [-- <extra forge merge args>]
#
# On GitLab, this script confirms the MR is actually merged before reporting it;
# an auto-merge-queued or unconfirmed request leaves the poll armed and records
# no landed outcome. bin/fm-merge-outcome-lib.sh owns a confirmed merge's
# destination, normal-case deduplication, and at-least-once recovery.
# A landed merge whose outcome cannot be written is reported loudly rather than
# misreported as a failed merge.
set -eu

usage() {
  sed -n '2,${/^#/!q;p;}' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  -h | --help)
    usage
    exit 0
    ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-merge-outcome-lib.sh
. "$SCRIPT_DIR/fm-merge-outcome-lib.sh"
# shellcheck source=bin/fm-merge-authority-lib.sh
. "$SCRIPT_DIR/fm-merge-authority-lib.sh"
# shellcheck source=bin/fm-afk-contract.sh
. "$SCRIPT_DIR/fm-afk-contract.sh"

if [ "$#" -lt 2 ]; then
  echo "error: invalid PR merge request" >&2
  exit 2
fi
NO_TASK=false
ID=$1
if [ "$1" = --no-task ]; then
  NO_TASK=true
  ID=
fi
RAW_URL=$2
if { [ "$NO_TASK" = false ] && ! fm_pr_task_id_valid "$ID"; } || ! fm_pr_url_parse "$RAW_URL"; then
  echo "error: invalid PR merge request" >&2
  exit 2
fi
URL=$FM_PR_URL
PROVIDER=$FM_PR_PROVIDER
PR_HOST=$FM_PR_HOST
PR_PATH=$FM_PR_PATH
PR_OWNER=$FM_PR_OWNER
PR_REPO=$FM_PR_REPO
PR_NUMBER=$FM_PR_NUMBER
# gh and gh-axi address github.com unless told otherwise, so a GitHub Enterprise
# host is exported once here and every forge call this run makes addresses the
# host the parsed identity names, including the gh merge command that carries
# only owner and repository. A gitlab, gerrit, or forgejo run keeps its own
# per-call host handling.
if [ "$PROVIDER" = github ]; then
  fm_pr_github_host_export "$PR_HOST"
fi
# glab resolves the instance from the project URL passed to -R, so the host is
# rebuilt from the parsed identity rather than read from any ambient default.
PROJECT_URL="https://$FM_PR_HOST/$FM_PR_PATH"
# Firstmate never submits a Gerrit change, even though gerrit-axi can, so the
# refusal is stated rather than left as a silently absent provider branch.
# Submitting a Gerrit change means first recording a Code-Review+2, which is a
# positive attributed claim that a named human approved the change, read by
# colleagues and by any audit of the repository. Firstmate must not manufacture
# one. The server permitting self-approval is what makes this a policy boundary
# rather than a capability limit, so it is enforced here rather than assumed.
if [ "$PROVIDER" = gerrit ]; then
  echo "error: firstmate does not submit a Gerrit change: submitting requires an attributed human approval it must not manufacture, so a human submits the change on the server" >&2
  exit 2
fi
shift 2

watch_name_valid() {  # <home>/<watch-id>
  local LC_ALL=C
  [[ "$1" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*/[a-z0-9][a-z0-9-]*$ ]]
}

ATTENDED_OVERRIDE=false
UPDATE_BRANCH=false
ALLOW_NO_PIPELINE=false
ALLOW_RED=()
ALLOW_MISSING=()
EXPECTED_HEAD=
ALLOW_WATCH=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --attended-override)
      ATTENDED_OVERRIDE=true
      shift
      ;;
    --update-branch)
      UPDATE_BRANCH=true
      shift
      ;;
    --update-branch=*)
      echo "error: --update-branch takes no value" >&2
      exit 2
      ;;
    --attended-override=*)
      echo "error: --attended-override takes no value" >&2
      exit 2
      ;;
    --allow-red)
      [ -n "${2:-}" ] || { echo "error: --allow-red requires a check name" >&2; exit 2; }
      [ "${#ALLOW_RED[@]}" -eq 0 ] || { echo "error: --allow-red may be specified only once" >&2; exit 2; }
      ALLOW_RED+=("$2")
      shift 2
      ;;
    --allow-red=*)
      echo "error: --allow-red requires a separate check name argument" >&2
      exit 2
      ;;
    --allow-missing)
      [ -n "${2:-}" ] || { echo "error: --allow-missing requires a check name" >&2; exit 2; }
      [ "${#ALLOW_MISSING[@]}" -eq 0 ] || { echo "error: --allow-missing may be specified only once" >&2; exit 2; }
      ALLOW_MISSING+=("$2")
      shift 2
      ;;
    --allow-missing=*)
      echo "error: --allow-missing requires a separate check name argument" >&2
      exit 2
      ;;
    --allow-no-pipeline)
      ALLOW_NO_PIPELINE=true
      shift
      ;;
    --allow-no-pipeline=*)
      echo "error: --allow-no-pipeline takes no value" >&2
      exit 2
      ;;
    --allow-watch)
      [ -z "$ALLOW_WATCH" ] || { echo "error: --allow-watch may be specified only once" >&2; exit 2; }
      watch_name_valid "${2:-}" || { echo "error: --allow-watch requires <home>/<watch-id>" >&2; exit 2; }
      ALLOW_WATCH=$2
      shift 2
      ;;
    --allow-watch=*)
      echo "error: --allow-watch requires a separate <home>/<watch-id> argument" >&2
      exit 2
      ;;
    --expected-head)
      if [ -n "$EXPECTED_HEAD" ]; then
        echo "error: --expected-head may be specified only once" >&2
        exit 2
      fi
      case "${2:-}" in
        ''|--*)
          echo "error: --expected-head requires a full commit sha" >&2
          exit 2
          ;;
      esac
      EXPECTED_HEAD=$2
      shift 2
      ;;
    --expected-head=*)
      echo "error: --expected-head requires a separate full commit sha argument" >&2
      exit 2
      ;;
    --) shift; break ;;
    *) break ;;
  esac
done

no_task_refused() {  # <reason>
  echo "error: --no-task $1" >&2
  exit 2
}

require_no_task_form() {  # <forge argument>...
  [ "$PROVIDER" = github ] || no_task_refused "merges only GitHub pull requests, not one on $PROVIDER"
  [ "$ATTENDED_OVERRIDE" = false ] || no_task_refused "does not take --attended-override"
  [ "${#ALLOW_RED[@]}" -eq 0 ] || no_task_refused "does not take --allow-red"
  [ "${#ALLOW_MISSING[@]}" -eq 0 ] || no_task_refused "does not take --allow-missing"
  [ "$ALLOW_NO_PIPELINE" = false ] || no_task_refused "does not take --allow-no-pipeline"
  [ -z "$ALLOW_WATCH" ] || no_task_refused "does not take --allow-watch"
  [ "$UPDATE_BRANCH" = false ] || no_task_refused "does not take --update-branch"
  [ -n "$EXPECTED_HEAD" ] || no_task_refused "requires --expected-head <full-sha>"
  case "$#:${1:-}" in
    0: | 1:--squash | 1:--merge) ;;
    *) no_task_refused "takes only --squash or --merge for the forge, one of them, not: $*" ;;
  esac
}
[ "$NO_TASK" = false ] || require_no_task_form "$@"
if [ "$UPDATE_BRANCH" = true ] && [ "$PROVIDER" != github ]; then
  echo "error: --update-branch applies only to GitHub" >&2
  exit 2
fi
if [ -n "$EXPECTED_HEAD" ] && ! fm_pr_head_valid "$EXPECTED_HEAD"; then
  echo "error: --expected-head requires a full lowercase commit sha" >&2
  exit 2
fi
# --allow-red names one check run to waive, which only GitHub's per-check
# reading can match. GitLab and Forgejo each collapse their checks into a
# single head verdict - a head pipeline status and a combined commit status -
# so there is no per-check name to waive there; GitLab's only waiver is the
# whole-pipeline absence --allow-no-pipeline covers. Refuse the combination
# rather than accept a flag that would be silently dropped into a refusal the
# caller cannot explain.
if [ "${#ALLOW_RED[@]}" -gt 0 ]; then
  case "$PROVIDER" in
    gitlab)
      echo "error: --allow-red does not apply to GitLab, where a merge already requires the head pipeline to have succeeded; --allow-no-pipeline waives only a merge request with no head pipeline at all" >&2
      exit 2
      ;;
    forgejo)
      echo "error: --allow-red does not apply to Forgejo, where a merge already requires the head's combined commit status to have succeeded" >&2
      exit 2
      ;;
  esac
fi
# --allow-no-pipeline waives only GitLab's own reading of a merge request that
# has no head pipeline at all. GitHub's per-check waivers and Forgejo's
# combined status have no such state to waive, so it is refused there too.
if [ "$ALLOW_NO_PIPELINE" = true ] && [ "$PROVIDER" != gitlab ]; then
  echo "error: --allow-no-pipeline applies only to GitLab, where it waives a merge request that has no head pipeline at all" >&2
  exit 2
fi
if [ "${#ALLOW_MISSING[@]}" -gt 0 ]; then
  case "$PROVIDER" in
    gitlab)
      echo "error: --allow-missing does not apply to GitLab, where a merge already requires the head pipeline to have succeeded; --allow-no-pipeline waives only a merge request with no head pipeline at all" >&2
      exit 2
      ;;
    forgejo)
      echo "error: --allow-missing does not apply to Forgejo, where a merge already requires the head's combined commit status to have succeeded" >&2
      exit 2
      ;;
  esac
fi

caller_has_merge_method() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --squash|--merge|--rebase|--method|--method=*) return 0 ;;
    esac
  done
  return 1
}

# The merge method the caller's own extra arguments named, in the --flag,
# --method <value> and --method=<value> forms caller_has_merge_method accepts.
caller_merge_method() {
  local arg method='' pending=false
  for arg in "$@"; do
    if [ "$pending" = true ]; then
      method=$arg
      pending=false
      continue
    fi
    case "$arg" in
      --squash) method=squash ;;
      --merge) method=merge ;;
      --rebase) method=rebase ;;
      --method) pending=true ;;
      --method=*) method=${arg#--method=} ;;
    esac
  done
  printf '%s' "$method"
}

# Whether the caller's own extra arguments asked for auto-merge, including the
# --flag=value spelling the forge's flag parser accepts. --disable-auto cancels
# the request, and gh exposes no short option that could bundle either flag.
caller_requested_auto_merge() {
  local arg requested=1
  for arg in "$@"; do
    case "$arg" in
      --auto) requested=0 ;;
      --auto=*)
        case "${arg#--auto=}" in
          [tT]|[tT][rR][uU][eE]|1) requested=0 ;;
          *) requested=1 ;;
        esac
        ;;
      --disable-auto) requested=1 ;;
    esac
  done
  return "$requested"
}

# Whether the caller's own extra arguments set the commit subject or body,
# including gh's -t, -b, and -F short options inside a short-option cluster.
caller_has_commit_text() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --subject|--subject=*|--body|--body=*|--body-file|--body-file=*) return 0 ;;
      --*) ;;
      -*[tbF]*) return 0 ;;
    esac
  done
  return 1
}

# The "## What Changed" section of the PR body on stdin, without its heading
# or surrounding blank lines. It ends at the next level-two heading or the
# no-mistakes attestation comment; nothing is printed when it is absent.
# Lines inside a fenced code block (``` or ~~~, closed by a run of the same
# character at least as long) are never read as a heading or that comment;
# a ``` line whose info string holds a backtick is inline code, not a fence.
what_changed_section() {
  tr -d '\r' | awk '
    # The fence run a line opens or closes with: up to three spaces of
    # indent, then three or more backticks or tildes; empty when none. A
    # backtick run followed by another backtick is inline code, not a fence.
    function fence_run(line,   s, c, n) {
      s = line
      sub(/^ ? ? ?/, "", s)
      c = substr(s, 1, 1)
      if (c != "`" && c != "~") return ""
      n = 0
      while (substr(s, n + 1, 1) == c) n++
      if (n < 3) return ""
      if (c == "`" && index(substr(s, n + 1), "`")) return ""
      return substr(s, 1, n)
    }
    {
      run = fence_run($0)
      if (fence != "") {
        rest = $0
        sub(/^ ? ? ?/, "", rest)
        rest = substr(rest, length(run) + 1)
        if (run != "" && substr(run, 1, 1) == substr(fence, 1, 1) \
          && length(run) >= length(fence) && rest ~ /^[[:space:]]*$/) fence = ""
        if (inside) lines[++n] = $0
        next
      }
      if (run != "") {
        fence = run
        if (inside) lines[++n] = $0
        next
      }
    }
    /^## / { if (inside) exit; if ($0 ~ /^## What Changed[[:space:]]*$/) { inside = 1; next } }
    inside && /^<!-- no-mistakes-/ { exit }
    inside { lines[++n] = $0 }
    END {
      first = 1; last = n
      while (first <= last && lines[first] ~ /^[[:space:]]*$/) first++
      while (last >= first && lines[last] ~ /^[[:space:]]*$/) last--
      for (i = first; i <= last; i++) print lines[i]
    }'
}

# Opt-in config/pr-squash-summary: a GitHub squash merge whose caller passed no
# commit text of its own gets the PR title plus " (#N)" as its subject and the
# body's What Changed section as its body. Without that section, or when the PR
# text cannot be read, the repository's own squash text stands.
github_add_squash_summary() {
  local json title body
  case "$(caller_merge_method "$@")" in
    ''|[sS][qQ][uU][aA][sS][hH]) ;;
    *) return 0 ;;
  esac
  [ -e "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/pr-squash-summary" ] || return 0
  caller_has_commit_text "$@" && return 0
  if ! json=$(gh pr view "$URL" --json title,body 2>/dev/null) \
    || ! title=$(printf '%s' "$json" | jq -er '.title | strings | select(length > 0)' 2>/dev/null) \
    || ! body=$(printf '%s' "$json" | jq -r '.body // "" | strings' 2>/dev/null); then
    printf 'note: could not read the title and body of %s; the squash commit keeps the repository default text\n' "$URL" >&2
    return 0
  fi
  body=$(printf '%s\n' "$body" | what_changed_section)
  [ -n "$body" ] || return 0
  merge_args+=(--subject "$title (#$PR_NUMBER)" --body "$body")
}

reject_repo_overrides() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --repo|--repo=*)
        echo "error: extra merge arguments must not override the repository" >&2
        return 1
        ;;
      --*) ;;
      # A single-dash argument is a short-option cluster, which both CLIs expand
      # one character at a time, so -yR carries --repo exactly as a bare -R does.
      -*R*)
        echo "error: extra merge arguments must not override the repository" >&2
        return 1
        ;;
    esac
  done
}

reject_head_overrides() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --sha|--sha=*|--match-head-commit|--match-head-commit=*)
        echo "error: extra merge arguments must not override the head commit" >&2
        return 1
        ;;
    esac
  done
}

reject_protected_forge_args() {
  local arg
  [ "$ATTENDED_OVERRIDE" = true ] && return 0
  for arg in "$@"; do
    case "$arg" in
      --auto|--auto=*|--admin|--admin=*|--delete-branch|--delete-branch=*|--remove-source-branch|--remove-source-branch=*)
        echo "error: extra merge arguments must not request auto-merge, a protection bypass, or branch deletion; pass --attended-override only for an explicit captain instruction" >&2
        return 1
        ;;
      --*) ;;
      # A single-dash argument is a short-option cluster. -d is gh's
      # --delete-branch, and -yd carries it the same way -yR carries --repo.
      -*d*)
        echo "error: extra merge arguments must not request auto-merge, a protection bypass, or branch deletion; pass --attended-override only for an explicit captain instruction" >&2
        return 1
        ;;
    esac
  done
}

reject_repo_overrides "$@" || exit 1
reject_head_overrides "$@" || exit 1
reject_protected_forge_args "$@" || exit 1

FM_PR_GITHUB_AUTO_REQUESTED=false
if [ "$PROVIDER" = github ] && caller_requested_auto_merge "$@"; then
  FM_PR_GITHUB_AUTO_REQUESTED=true
fi
FM_PR_GITLAB_ASYNC_REQUESTED=false
if [ "$PROVIDER" = gitlab ]; then
  for arg in "$@"; do
    case "$arg" in
      --auto-merge|--when-pipeline-succeeds) FM_PR_GITLAB_ASYNC_REQUESTED=true ;;
      --auto-merge=*|--when-pipeline-succeeds=*)
        case "${arg#*=}" in
          [tT]|[tT][rR][uU][eE]|1) FM_PR_GITLAB_ASYNC_REQUESTED=true ;;
          [fF]|[fF][aA][lL][sS][eE]|0) FM_PR_GITLAB_ASYNC_REQUESTED=false ;;
        esac
        ;;
    esac
  done
fi
FM_PR_AWAY_POSTURE=false

fm_backlog_directory_present "$STATE" "state directory" || {
  echo "error: PR merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
}
META="$STATE/$ID.meta"

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-watches-lib.sh
. "$SCRIPT_DIR/fm-watches-lib.sh"
if [ "$NO_TASK" = true ]; then
  # shellcheck source=bin/fm-tasks-axi-lib.sh
  . "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
  # shellcheck source=bin/fm-role-lib.sh
  . "$SCRIPT_DIR/fm-role-lib.sh"
  # shellcheck source=bin/fm-dod-lib.sh
  . "$SCRIPT_DIR/fm-dod-lib.sh"
fi
# Those libraries source bin/fm-pr-lib.sh, which clears the parsed identity.
fm_pr_url_parse "$URL"
# Role partition: merging is MAIN-owned while attended; the Pi supervision
# branch reports the green PR and never merges (contract: bin/fm-lease-lib.sh;
# no-op in homes without a branch actor). While the away-posture record exists
# main is parked and this one action relocates to the branch, which then meets
# exactly the same gates below as main would: green at its live head,
# synchronous, under the record lock. This precedes
# reading the task record, because the wrong actor is refused for its role
# whatever that record says.
# shellcheck source=bin/fm-lease-lib.sh
. "$SCRIPT_DIR/fm-lease-lib.sh"
fm_lease_forbid_branch "PR merge (fm-pr-merge)" --away-relocated

if [ "$NO_TASK" = false ]; then
  if [ ! -f "$META" ] || [ -L "$META" ]; then
    echo "error: task metadata is unavailable" >&2
    exit 1
  fi
  if ! fm_backlog_meta_spawn_gen_optional "$META" "$STATE"; then
    echo "error: PR merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
    exit 1
  fi
  MERGE_EXPECTED_SPAWN_GEN=$FM_BACKLOG_META_SPAWN_GEN
fi

MERGE_CONTROL_LOCK=
MERGE_META_LOCK=
WATCH_WORK=
merge_control_cleanup() {
  [ -z "$WATCH_WORK" ] || { rm -f -- "$WATCH_WORK"/*; rmdir -- "$WATCH_WORK"; } || true
  [ -z "$MERGE_META_LOCK" ] || fm_lock_release "$MERGE_META_LOCK" || true
  fm_afk_contract_lock_release || true
  [ -z "$MERGE_CONTROL_LOCK" ] || fm_lock_release "$MERGE_CONTROL_LOCK" || true
}
trap merge_control_cleanup EXIT
if [ "$NO_TASK" = false ]; then
  MERGE_CONTROL_LOCK="$STATE/.control-$ID.lock"
  fm_lock_acquire_wait "$MERGE_CONTROL_LOCK"
  if ! fm_backlog_meta_spawn_gen_optional "$META" "$STATE"; then
    echo "error: task $ID changed while waiting to merge; refusing: $FM_BACKLOG_TRANSITION_ERROR" >&2
    exit 1
  fi
  if [ "$FM_BACKLOG_META_SPAWN_GEN" != "$MERGE_EXPECTED_SPAWN_GEN" ]; then
    echo "error: task $ID changed incarnation while waiting to merge; refusing" >&2
    exit 1
  fi
fi

# Reading the merge request state needs both tools. Report them together and
# before anything is recorded, so a missing tool is a named prerequisite rather
# than a merge that is armed and then refused for an unexplained reason.
GITLAB_MISSING=
if [ "$PROVIDER" = gitlab ]; then
  command -v glab >/dev/null 2>&1 || GITLAB_MISSING="glab"
  if ! command -v jq >/dev/null 2>&1; then
    GITLAB_MISSING="${GITLAB_MISSING:+$GITLAB_MISSING and }jq"
  fi
  if [ -n "$GITLAB_MISSING" ]; then
    echo "error: merging a GitLab merge request requires $GITLAB_MISSING on PATH" >&2
    exit 1
  fi
fi
GITHUB_MISSING=
if [ "$PROVIDER" = github ]; then
  command -v gh >/dev/null 2>&1 || GITHUB_MISSING="gh"
  if ! command -v jq >/dev/null 2>&1; then
    GITHUB_MISSING="${GITHUB_MISSING:+$GITHUB_MISSING and }jq"
  fi
  if [ -n "$GITHUB_MISSING" ]; then
    echo "error: merging a GitHub pull request requires $GITHUB_MISSING on PATH" >&2
    exit 1
  fi
fi
# tea addresses a repo by slug only; the host comes from a named "tea login"
# rather than the URL, so the login registered for this exact host is
# resolved here too (bin/fm-pr-check.sh already refused arming without one,
# but a login can be removed or renamed after arming, so this is re-derived
# fresh rather than trusted from that earlier check).
FORGEJO_MISSING=
FORGEJO_LOGIN=
if [ "$PROVIDER" = forgejo ]; then
  command -v tea >/dev/null 2>&1 || FORGEJO_MISSING="tea"
  if ! command -v jq >/dev/null 2>&1; then
    FORGEJO_MISSING="${FORGEJO_MISSING:+$FORGEJO_MISSING and }jq"
  fi
  if [ -n "$FORGEJO_MISSING" ]; then
    echo "error: merging a Forgejo pull request requires $FORGEJO_MISSING on PATH" >&2
    exit 1
  fi
  FORGEJO_LOGIN=$(fm_pr_forgejo_login "$PR_HOST") || {
    echo "error: merging a Forgejo pull request at $PR_HOST requires exactly one 'tea login' registered for that host (see 'tea login list')" >&2
    exit 1
  }
fi

# The recorded head is read before bin/fm-pr-check.sh rewrites the metadata,
# because that script re-records pr= and drops a pr_head= it cannot resolve.
RECORDED_HEAD=
if [ "$PROVIDER" = gitlab ] || [ "$PROVIDER" = forgejo ]; then
  RECORDED_HEAD=$(grep '^pr_head=' "$META" | tail -1 | cut -d= -f2- || true)
fi

# Pre-merge conditions for a GitLab merge request, read from one live view of
# the merge request. Sets FM_PR_MERGE_HEAD to the verified head on success and
# returns non-zero after reporting every condition that failed.
FM_PR_MERGE_HEAD=
FM_PR_GITLAB_ASYNC_CONFIGURED=false
FM_PR_EXPECTED_HEAD_REFUSAL=

note_expected_head() {
  if [ -n "$EXPECTED_HEAD" ] && [ "$1" != "$EXPECTED_HEAD" ]; then
    FM_PR_EXPECTED_HEAD_REFUSAL="  - the live head is \"$1\", not the expected head $EXPECTED_HEAD"
  else
    FM_PR_EXPECTED_HEAD_REFUSAL=
  fi
}

gitlab_verify_mergeable() {
  local json fields line pipeline_waived
  local total=0 named=0 refusals=''
  local state='' detail='' conflicts='' discussions=''
  local live_head='' pipeline_sha='' pipeline_status='' pipeline_absent='' async_configured=''

  # GITLAB_HOST is set to the same host the project URL already carries, so the
  # instance is taken from the parsed URL by both signals and never from the
  # operator's configured default.
  if ! json=$(GITLAB_HOST="$FM_PR_HOST" glab mr view "$PR_NUMBER" -R "$PROJECT_URL" -F json 2>/dev/null) \
    || [ -z "$json" ]; then
    echo "error: could not read the GitLab merge request state before merging" >&2
    return 1
  fi
  # One named field per line. The names keep a trailing empty value readable
  # after command substitution strips blank lines, and an absent or null field
  # becomes an empty string or the literal "null", neither of which satisfies any
  # check below, so an unreadable field refuses the merge instead of passing it.
  if ! fields=$(printf '%s' "$json" | jq -r '
      if type == "object" then
        "state=" + ((.state // "") | tostring),
        "detail=" + ((.detailed_merge_status // "") | tostring),
        "conflicts=" + (.has_conflicts | tostring),
        "discussions=" + (.blocking_discussions_resolved | tostring),
        "head=" + ((.sha // "") | tostring),
        "pipeline_sha=" + ((.head_pipeline.sha // "") | tostring),
        "pipeline_status=" + ((.head_pipeline.status // "") | tostring),
        "pipeline_absent=" + (if has("head_pipeline") and .head_pipeline == null then "true" else "false" end),
        "async_configured=" + (if .merge_when_pipeline_succeeds == true or (.merge_after != null) then "true" else "false" end)
      else
        error("merge request payload is not an object")
      end' 2>/dev/null); then
    echo "error: could not read the GitLab merge request state before merging" >&2
    return 1
  fi
  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      detail=*) detail=${line#detail=} ;;
      conflicts=*) conflicts=${line#conflicts=} ;;
      discussions=*) discussions=${line#discussions=} ;;
      head=*) live_head=${line#head=} ;;
      pipeline_sha=*) pipeline_sha=${line#pipeline_sha=} ;;
      pipeline_status=*) pipeline_status=${line#pipeline_status=} ;;
      pipeline_absent=*) pipeline_absent=${line#pipeline_absent=} ;;
      async_configured=*) async_configured=${line#async_configured=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS
  # Every field named exactly once and no unnamed line: a value carrying a
  # newline would split into a line no name matches, so it is refused here
  # rather than silently truncated into a value a check could accept.
  if [ "$named" -ne 9 ] || [ "$total" -ne 9 ]; then
    echo "error: could not read the GitLab merge request state before merging" >&2
    return 1
  fi

  if ! fm_pr_head_valid "$live_head"; then
    echo "error: could not read the GitLab merge request head commit before merging" >&2
    return 1
  fi
  # A rebase moves the head and leaves the recorded value behind, so the
  # disagreement is reported and the live head is what gets verified and merged.
  if [ -n "$RECORDED_HEAD" ] && [ "$RECORDED_HEAD" != "$live_head" ]; then
    printf 'notice: recorded head %s disagrees with the live head %s; verifying the live head\n' \
      "$RECORDED_HEAD" "$live_head" >&2
  fi

  [ "$state" = opened ] \
    || refusals="$refusals  - state is \"${state:-unreadable}\", not open
"
  [ "$detail" = mergeable ] \
    || refusals="$refusals  - detailed_merge_status is \"${detail:-unreadable}\", not mergeable
"
  [ "$conflicts" = false ] \
    || refusals="$refusals  - has_conflicts is \"${conflicts:-unreadable}\", not false
"
  [ "$discussions" = true ] \
    || refusals="$refusals  - blocking_discussions_resolved is \"${discussions:-unreadable}\", not true
"
  # The waiver covers only a head_pipeline GitLab reports as null; a failed,
  # running, canceled, or stale pipeline is a verdict, not an absence of one.
  pipeline_waived=false
  if [ "$ALLOW_NO_PIPELINE" = true ] && [ "$pipeline_absent" = true ]; then
    pipeline_waived=true
  else
    [ "$pipeline_status" = success ] \
      || refusals="$refusals  - the head pipeline status is \"${pipeline_status:-none}\", not success
"
    [ "$pipeline_sha" = "$live_head" ] \
      || refusals="$refusals  - the head pipeline ran at \"${pipeline_sha:-none}\", not at the current head $live_head
"
  fi

  note_expected_head "$live_head"
  if [ -n "$FM_PR_EXPECTED_HEAD_REFUSAL" ]; then
    refusals="$refusals$FM_PR_EXPECTED_HEAD_REFUSAL
"
  fi

  if [ -n "$refusals" ]; then
    printf 'error: refusing to merge %s\n' "$URL" >&2
    printf '%s' "$refusals" >&2
    return 1
  fi

  if [ "$pipeline_waived" = true ]; then
    printf 'verified: %s is open and mergeable at head %s, with no head pipeline, waived by --allow-no-pipeline\n' \
      "$URL" "$live_head" >&2
  else
    printf 'verified: %s is open and mergeable, with a successful pipeline at head %s\n' \
      "$URL" "$live_head" >&2
  fi
  FM_PR_MERGE_HEAD=$live_head
  FM_PR_GITLAB_ASYNC_CONFIGURED=$async_configured
}

# Pre-merge conditions for a Forgejo pull request, read from one live view of
# it. tea's single-PR view ignores field selection entirely (verified against
# a real instance), so the raw API is read directly through "tea api" instead
# of any tea subcommand, exactly like glab's JSON view above but through
# Forgejo/Gitea's REST API. Sets FM_PR_MERGE_HEAD to the verified head on
# success and returns non-zero after reporting every condition that failed.
#
# Forgejo has no merge-queue or scheduled-merge concept to detect, so unlike
# GitHub and GitLab this never sets an async/queued signal: every accepted
# Forgejo merge here is immediate. Shares FM_PR_MERGE_HEAD, declared above.
forgejo_verify_mergeable() {
  local pr_json status_json fields line
  local total=0 named=0 refusals=''
  local state='' mergeable='' draft='' live_head='' ci_state='' page_state='' page_count='' page=1

  if ! pr_json=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
      "/repos/{owner}/{repo}/pulls/$PR_NUMBER" 2>/dev/null) || [ -z "$pr_json" ]; then
    echo "error: could not read the Forgejo pull request state before merging" >&2
    return 1
  fi
  if ! fields=$(printf '%s' "$pr_json" | jq -r '
      if type == "object" then
        "state=" + ((.state // "") | tostring),
        "mergeable=" + (.mergeable | tostring),
        "draft=" + (.draft | tostring),
        "head=" + ((.head.sha // "") | tostring)
      else
        error("pull request payload is not an object")
      end' 2>/dev/null); then
    echo "error: could not read the Forgejo pull request state before merging" >&2
    return 1
  fi
  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      mergeable=*) mergeable=${line#mergeable=} ;;
      draft=*) draft=${line#draft=} ;;
      head=*) live_head=${line#head=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS
  if [ "$named" -ne 4 ] || [ "$total" -ne 4 ]; then
    echo "error: could not read the Forgejo pull request state before merging" >&2
    return 1
  fi

  if ! fm_pr_head_valid "$live_head"; then
    echo "error: could not read the Forgejo pull request head commit before merging" >&2
    return 1
  fi
  if [ -n "$RECORDED_HEAD" ] && [ "$RECORDED_HEAD" != "$live_head" ]; then
    printf 'notice: recorded head %s disagrees with the live head %s; verifying the live head\n' \
      "$RECORDED_HEAD" "$live_head" >&2
  fi

  # An absent combined status (no statuses on any page, as a repo with no
  # configured Actions reports) is a real "none" here rather than nothing to
  # check, the same reading GitLab's null head_pipeline gets above. The
  # endpoint computes its combined state from one page of the latest status
  # per context, so every page is read until an empty one and the head is
  # green only when each non-empty page is; the first page that is not
  # success, or that cannot be read, decides the refusal.
  ci_state=none
  while :; do
    if ! status_json=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
        "/repos/{owner}/{repo}/commits/$live_head/status?limit=50&page=$page" 2>/dev/null) \
      || ! fields=$(printf '%s' "$status_json" | jq -r '
          if type == "object" and ((.statuses // []) | type) == "array" then
            "count=" + ((.statuses // []) | length | tostring),
            "state=" + ((.state // "") | tostring)
          else
            error("status payload is not a combined status")
          end' 2>/dev/null); then
      ci_state=unreadable
      break
    fi
    page_count='' page_state=''
    while IFS= read -r line; do
      case "$line" in
        count=*) page_count=${line#count=} ;;
        state=*) page_state=${line#state=} ;;
      esac
    done <<FIELDS
$fields
FIELDS
    [ "$page_count" != 0 ] || break
    if [ "$page_state" != success ]; then
      ci_state=${page_state:-unreadable}
      break
    fi
    ci_state=success
    page=$((page + 1))
    # A server that ignores the page parameter would repeat a non-empty page
    # forever, so an implausible page count is unreadable rather than green.
    if [ "$page" -gt 100 ]; then
      ci_state=unreadable
      break
    fi
  done

  [ "$state" = open ] \
    || refusals="$refusals  - state is \"${state:-unreadable}\", not open
"
  [ "$mergeable" = true ] \
    || refusals="$refusals  - mergeable is \"${mergeable:-unreadable}\", not true
"
  # Only a positive draft reading refuses: an instance too old to report the
  # field still refuses a work-in-progress merge server side.
  [ "$draft" != true ] \
    || refusals="$refusals  - the pull request is a draft
"
  [ "$ci_state" = success ] \
    || refusals="$refusals  - the combined commit status is \"$ci_state\", not success
"

  note_expected_head "$live_head"
  if [ -n "$FM_PR_EXPECTED_HEAD_REFUSAL" ]; then
    refusals="$refusals$FM_PR_EXPECTED_HEAD_REFUSAL
"
  fi

  if [ -n "$refusals" ]; then
    printf 'error: refusing to merge %s\n' "$URL" >&2
    printf '%s' "$refusals" >&2
    return 1
  fi
  printf 'verified: %s is open and mergeable, with a successful combined status at head %s\n' \
    "$URL" "$live_head" >&2
  FM_PR_MERGE_HEAD=$live_head
}

# The caller's own extra arguments may only name a merge method, in the same
# forms caller_merge_method reads. There is no translation from a gh/glab-style
# flag such as --auto, --admin, or --delete-branch into a Forgejo API field
# yet (reject_protected_forge_args above already forbids those exact spellings
# outright), so anything else is refused rather than silently dropped.
forgejo_reject_unsupported_args() {
  local arg pending=false
  for arg in "$@"; do
    if [ "$pending" = true ]; then
      pending=false
      continue
    fi
    case "$arg" in
      --squash|--merge|--rebase) ;;
      --method) pending=true ;;
      --method=*) ;;
      *)
        echo "error: extra merge arguments are not yet supported for Forgejo merges" >&2
        return 1
        ;;
    esac
  done
}

# The merge style a Forgejo merge uses when the caller names none: the
# repository's own default_merge_style, read live through the same tea login,
# so a repository that allows only squash or rebase merges is not sent a merge
# commit it refuses. An unreadable or unrecognized value is refused rather than
# replaced by a style chosen here.
forgejo_default_merge_style() {
  local repo_json style
  repo_json=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
    "/repos/{owner}/{repo}" 2>/dev/null) || repo_json=
  style=$(printf '%s' "$repo_json" | jq -r '
    if type == "object" and (.default_merge_style | type) == "string"
    then .default_merge_style else "" end' 2>/dev/null) || style=
  case "$style" in
    merge|rebase|rebase-merge|squash|fast-forward-only) printf '%s' "$style" ;;
    *)
      echo "error: refusing to merge $URL: the repository's default merge style could not be read; name one with --merge, --rebase, --squash, or --method <style>" >&2
      return 1
      ;;
  esac
}

# Every GitHub check that is not green in the given live pull-request JSON, one
# name per line. An entry is green when it is a status context whose state is
# SUCCESS, or a check run that completed with SUCCESS, NEUTRAL, or SKIPPED (so
# a pending check is not green either). Exits nonzero when the rollup cannot be
# read, so a malformed answer is a failed read and never an empty red set.
#
# The rollup can hold several runs of one check name at the same head, because
# GitHub cancels a pull request's in-flight run when the base branch advances
# and re-triggers it; the cancelled run stays in the rollup beside the passing
# re-run. A check is therefore judged by its current run rather than by any run
# that a later one superseded, which is what makes this agree with GitHub's own
# CLEAN mergeStateStatus instead of refusing a pull request GitHub considers
# mergeable.
#
# Supersession applies only among check runs with the same reported name. A
# name is dropped from the red set only when every non-green run is COMPLETED,
# has a whole-second UTC startedAt, and started strictly before a green run.
# Status contexts are never grouped or superseded, and every non-green one is
# reported independently. A still-running, queued, undated, or tied check run
# stays red. A name whose runs are all green needs no timestamp, while a name
# with no green run stays red.
#
# The reported name is also what --allow-red matches. An unnamed check run is
# grouped alone and can neither supersede nor be superseded, because unrelated
# unnamed checks must not be treated as one.
github_checks_not_green() {
  local json=$1
  printf '%s' "$json" | jq -r --argjson settled_only "${2:-false}" '
    def settled_at:
      if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")
      then . else null end;
    if (.statusCheckRollup | type) != "array" then error("no check rollup") else . end
    | [ .statusCheckRollup
        | to_entries[]
        | .key as $i
        | .value
        | select($settled_only == false or
            (if .__typename == "CheckRun" then .status == "COMPLETED"
             else .state != "PENDING" and .state != "EXPECTED" end))
        | if .__typename == "CheckRun" then
            {
              kind: "check_run",
              name: (.name // ""),
              completed: (.status == "COMPLETED"),
              ok: (.status == "COMPLETED" and (.conclusion == "SUCCESS" or .conclusion == "NEUTRAL" or .conclusion == "SKIPPED")),
              at: (.startedAt | settled_at)
            }
            | . + {group: (if .name == "" then ["", $i] else [.name, -1] end)}
          else
            {kind: "status_context", name: (.context // ""), ok: (.state == "SUCCESS")}
          end
      ]
    | . as $entries
    | (
        ($entries[]
          | select(.kind == "status_context" and (.ok | not))
          | .name
        ),
        ($entries
          | [.[] | select(.kind == "check_run")]
          | group_by(.group)[]
          | {
              name: .[0].name,
              reds: [.[] | select(.ok | not)],
              newest_green: ([.[] | select(.ok) | .at | select(. != null)] | max)
            }
          | select(
              (.reds | length) > 0
              and (
                .newest_green == null
                or any(.reds[]; (.completed | not) or .at == null)
                or ([.reds[] | .at] | max) >= .newest_green
              )
            )
          | .name
        )
      )
    | if . == "" then "(unnamed check)" else . end
  ' 2>/dev/null || return 1
}

# Say what was verified, and set FM_PR_GITHUB_CHECKS for the line of a merge
# without a task. An empty list of checks is told apart only there.
FM_PR_GITHUB_CHECKS=
github_report_verified() {  # <view json> <head>
  FM_PR_GITHUB_CHECKS=green
  if [ "$NO_TASK" = true ] && jq -e '.statusCheckRollup == []' <<< "$1" >/dev/null; then
    FM_PR_GITHUB_CHECKS="no checks ran"
    printf 'verified: %s is open and mergeable at head %s; no checks ran\n' "$URL" "$2" >&2
    return 0
  fi
  printf 'verified: %s is open and mergeable, with every unwaived required check reported and every unwaived check green at head %s\n' \
    "$URL" "$2" >&2
}

# Pre-merge conditions from a live PR view, base requirements, and head producers.
# Sets FM_PR_MERGE_HEAD to the verified head on success. Returns 3, rather than
# the usual 1, when mergeable=UNKNOWN is the only failing condition, so the
# caller can retry a still-computing mergeability read instead of refusing.
github_verify_mergeable() {
  local json fields line red failed name covered missing unreported producers pending
  local total=0 named=0 refusals='' mergeable_refusal=''
  local state='' draft='' mergeable='' merge_state='' live_head='' base=''
  FM_PR_GITHUB_BEHIND=false
  FM_PR_GITHUB_CHECKS_PENDING=false
  FM_PR_GITHUB_CHECKS_FAILED=false
  FM_PR_GITHUB_OTHER_REFUSAL=false
  FM_PR_GITHUB_UNREPORTED=false
  FM_PR_GITHUB_LIVE_HEAD=

  if ! json=$(gh pr view "$URL" --json state,isDraft,mergeable,mergeStateStatus,headRefOid,baseRefName,statusCheckRollup 2>/dev/null) \
    || [ -z "$json" ]; then
    echo "error: could not read the GitHub pull request state before merging" >&2
    return 1
  fi
  if ! fields=$(printf '%s' "$json" | jq -r '
      if type == "object" then
        "state=" + ((.state // "") | tostring),
        "mergeable=" + ((.mergeable // "") | tostring),
        "merge_state=" + ((.mergeStateStatus // "") | tostring),
        "head=" + ((.headRefOid // "") | tostring),
        "base=" + ((.baseRefName // "") | tostring)
      else
        error("pull request payload is not an object")
      end' 2>/dev/null); then
    echo "error: could not read the GitHub pull request state before merging" >&2
    return 1
  fi
  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      mergeable=*) mergeable=${line#mergeable=} ;;
      merge_state=*) merge_state=${line#merge_state=} ;;
      head=*) live_head=${line#head=} ;;
      base=*) base=${line#base=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS
  if [ "$named" -ne 5 ] || [ "$total" -ne 5 ] || [ -z "$base" ]; then
    echo "error: could not read the GitHub pull request state before merging" >&2
    return 1
  fi

  draft=$(fm_pr_json_draft_state "$json")
  if ! fm_pr_head_valid "$live_head"; then
    echo "error: could not read the GitHub pull request head commit before merging" >&2
    return 1
  fi
  FM_PR_GITHUB_LIVE_HEAD=$live_head
  [ "$merge_state" != BEHIND ] || FM_PR_GITHUB_BEHIND=true
  if ! red=$(github_checks_not_green "$json"); then
    echo "error: could not read the GitHub pull request state before merging" >&2
    return 1
  fi
  # Reuse current-run supersession when separating settled failures from waits.
  if ! failed=$(github_checks_not_green "$json" true); then
    echo "error: could not read the GitHub pull request checks before merging" >&2
    return 1
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    [ "${#ALLOW_RED[@]}" -eq 0 ] || [ "${ALLOW_RED[0]}" != "$name" ] || continue
    FM_PR_GITHUB_CHECKS_FAILED=true
  done <<EOF
$failed
EOF
  pending=$(printf '%s' "$json" | jq -r '.statusCheckRollup[] |
    if .__typename == "CheckRun" and .status != "COMPLETED" then .name // "(unnamed check)"
    elif .__typename == "StatusContext" and (.state == "PENDING" or .state == "EXPECTED") then .context // "(unnamed check)"
    else empty end' 2>/dev/null) || pending=''
  [ -z "$pending" ] || FM_PR_GITHUB_CHECKS_PENDING=true

  case "$state" in
    [oO][pP][eE][nN]) ;;
    *)
      FM_PR_GITHUB_OTHER_REFUSAL=true
      refusals="$refusals  - state is \"${state:-unreadable}\", not open
"
      ;;
  esac
  if [ "$draft" != false ]; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals  - the pull request is a draft
"
  fi
  if [ "$mergeable" != MERGEABLE ]; then
    mergeable_refusal="  - mergeable is \"${mergeable:-unreadable}\", not MERGEABLE
"
    [ "$mergeable" = UNKNOWN ] || FM_PR_GITHUB_OTHER_REFUSAL=true
  fi
  if [ "$merge_state" = DIRTY ]; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals  - mergeStateStatus is DIRTY (conflicts)
"
  fi

  uncovered=''
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    covered=0
    if [ "${#ALLOW_RED[@]}" -gt 0 ]; then
      for check in "${ALLOW_RED[@]}"; do
        [ "$check" = "$name" ] && covered=1
      done
    fi
    [ "$covered" -eq 1 ] || {
      refusals="$refusals  - check '$name' is not green
"
      uncovered="${uncovered:+$uncovered, }$name"
    }
  done <<EOF
$red
EOF

  unreported=''
  if ! github_read_required_contexts "$base"; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    while IFS= read -r line; do
      refusals="$refusals  - $line, so a required check that has not reported cannot be ruled out
"
    done <<EOF
$FM_PR_GITHUB_REQUIRED_ERROR
EOF
  fi
  FM_PR_GITHUB_REQUIRED=$(jq -c --argjson expected "$EXPECTED_CHECKS" '. + $expected' <<< "$FM_PR_GITHUB_REQUIRED") \
    || { echo "error: the expected checks could not be added to the required ones" >&2; return 1; }
  if ! github_read_required_producers "$live_head"; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals  - required check producers at head $live_head could not be read
"
  fi
  producers=$FM_PR_GITHUB_PRODUCERS
  if ! missing=$(github_required_checks_missing "$json" "$FM_PR_GITHUB_REQUIRED" "$producers"); then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals  - the GitHub pull request check rollup could not be read
"
  else
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      [ "${#ALLOW_MISSING[@]}" -gt 0 ] && [ "${ALLOW_MISSING[0]}" = "$name" ] && continue
      refusals="$refusals  - required check '$name' has not reported at head $live_head
"
      FM_PR_GITHUB_UNREPORTED=true
      unreported="${unreported:+$unreported, }$name"
    done <<EOF
$missing
EOF
  fi

  note_expected_head "$live_head"
  if [ -n "$FM_PR_EXPECTED_HEAD_REFUSAL" ]; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals$FM_PR_EXPECTED_HEAD_REFUSAL
"
  fi

  if [ -n "$mergeable_refusal" ]; then
    if [ -z "$refusals" ] && [ "$mergeable" = UNKNOWN ]; then
      return 3
    fi
    refusals="$refusals$mergeable_refusal"
  fi

  if [ -n "$refusals" ]; then
    printf 'error: refusing to merge %s\n' "$URL" >&2
    printf '%s' "$refusals" >&2
    [ -z "$uncovered" ] || printf 'error: these checks are not green: %s\n' "$uncovered" >&2
    [ -z "$unreported" ] || printf 'error: these required checks have not reported: %s\n' "$unreported" >&2
    return 1
  fi
  github_report_verified "$json" "$live_head"
  FM_PR_MERGE_HEAD=$live_head
  FM_PR_GITHUB_BASE=$base
}

github_update_behind_branch() {
  local old_head=$FM_PR_MERGE_HEAD new_head='' attempt_error status
  local poll=${mergeable_retry_delay:-3} deadline
  deadline=$((SECONDS + poll * 5))
  attempt_error=$(mktemp "${TMPDIR:-/tmp}/fm-pr-merge-update.XXXXXX") || return 1
  if ! gh api --method PUT "repos/$PR_OWNER/$PR_REPO/pulls/$PR_NUMBER/update-branch" \
    -f "expected_head_sha=$old_head"; then
    rm -f "$attempt_error"
    return 1
  fi
  while :; do
    status=0
    github_verify_mergeable 2> "$attempt_error" || status=$?
    if [ -z "$FM_PR_GITHUB_LIVE_HEAD" ]; then
      cat "$attempt_error" >&2
      rm -f "$attempt_error"
      return 1
    fi
    if [ -z "$new_head" ] && [ "$FM_PR_GITHUB_LIVE_HEAD" != "$old_head" ]; then
      new_head=$FM_PR_GITHUB_LIVE_HEAD
      if ! record_pr_metadata || ! grep -qxF "pr_head=$new_head" "$META"; then
        echo "error: could not record the updated GitHub head $new_head" >&2
        rm -f "$attempt_error"
        return 1
      fi
    fi
    if [ -n "$new_head" ] && [ "$FM_PR_GITHUB_LIVE_HEAD" != "$new_head" ]; then
      echo "error: the GitHub pull request head moved again after its branch update" >&2
      rm -f "$attempt_error"
      return 1
    fi
    if [ "$status" -ne 0 ] && [ "$status" -ne 3 ] && { [ "$FM_PR_GITHUB_CHECKS_FAILED" = true ] \
      || [ "$FM_PR_GITHUB_OTHER_REFUSAL" = true ] || {
      [ "$FM_PR_GITHUB_CHECKS_PENDING" != true ] \
      && [ "$FM_PR_GITHUB_UNREPORTED" != true ]; }; }; then
      cat "$attempt_error" >&2
      rm -f "$attempt_error"
      return 1
    fi
    if [ "$status" -eq 0 ] && [ -n "$new_head" ]; then
      if [ "$FM_PR_GITHUB_BEHIND" = false ]; then
        cat "$attempt_error" >&2
        rm -f "$attempt_error"
        return 0
      fi
      echo "error: the GitHub pull request head or base moved again after its branch update" >&2
      rm -f "$attempt_error"
      return 1
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      cat "$attempt_error" >&2
      if [ -z "$new_head" ]; then
        echo "error: $URL was updated but its new head is not visible yet; run the merge again once its checks pass" >&2
      else
        echo "error: $URL was updated to $new_head but its checks are not ready; run the merge again once its checks pass" >&2
      fi
      rm -f "$attempt_error"
      return 1
    fi
    sleep "$poll"
  done
}

# Read one live GitHub pull request view after gh returns. The selected
# fields distinguish a landed pull request from a merge-queue entry and retain
# the concrete state needed for a refusal. gh supplies the complete queue-aware
# view; if that post-merge read becomes unavailable, gh-axi is the degradation
# path that can prove only a landed merge. gh remains a pre-merge prerequisite.
FM_PR_GITHUB_STATE=
FM_PR_GITHUB_MERGED=
FM_PR_GITHUB_QUEUED=
FM_PR_GITHUB_BASE=
FM_PR_GITHUB_QUEUE_OBSERVED=false
github_read_outcome_with_gh() {
  local fields line
  local total=0 named=0
  local state='' merged='' queued='' base=''

  # shellcheck disable=SC2016  # GraphQL variables are literal query syntax.
  if ! fields=$(gh api graphql \
    -f query='query($owner:String!,$repo:String!,$number:Int!){repository(owner:$owner,name:$repo){pullRequest(number:$number){state merged isInMergeQueue baseRefName}}}' \
    -F "owner=$PR_OWNER" -F "repo=$PR_REPO" -F "number=$PR_NUMBER" \
    --jq '.data.repository.pullRequest | "state=" + (.state // ""), "merged=" + (.merged | tostring), "queued=" + (.isInMergeQueue | tostring), "base=" + (.baseRefName // "")' \
    2>/dev/null) || [ -z "$fields" ]; then
    return 1
  fi
  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      merged=*) merged=${line#merged=} ;;
      queued=*) queued=${line#queued=} ;;
      base=*) base=${line#base=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS
  if [ "$named" -ne 4 ] || [ "$total" -ne 4 ] || [ -z "$state" ] \
    || { [ "$merged" != true ] && [ "$merged" != false ]; } \
    || { [ "$queued" != true ] && [ "$queued" != false ]; } \
    || [ -z "$base" ]; then
    return 1
  fi

  FM_PR_GITHUB_STATE=$state
  FM_PR_GITHUB_MERGED=$merged
  FM_PR_GITHUB_QUEUED=$queued
  FM_PR_GITHUB_BASE=$base
  FM_PR_GITHUB_QUEUE_OBSERVED=true
}

github_read_outcome_with_gh_axi() {
  local output state
  if ! output=$(gh-axi pr view "$PR_NUMBER" --repo "$PR_OWNER/$PR_REPO" 2>/dev/null); then
    return 1
  fi
  if ! state=$(printf '%s\n' "$output" | awk '
    $1 == "state:" { count++; value=$2 }
    END { if (count == 1 && value != "") print value; else exit 1 }
  '); then
    return 1
  fi
  case "$state" in
    merged)
      FM_PR_GITHUB_STATE=MERGED
      FM_PR_GITHUB_MERGED=true
      FM_PR_GITHUB_QUEUED=false
      ;;
    *)
      FM_PR_GITHUB_STATE=$state
      FM_PR_GITHUB_MERGED=false
      FM_PR_GITHUB_QUEUED=unknown
      ;;
  esac
  FM_PR_GITHUB_BASE=
  FM_PR_GITHUB_QUEUE_OBSERVED=false
}

github_read_outcome() {
  local left="PR metadata and merge poll remain recorded"
  [ "$NO_TASK" = false ] || left="nothing watches it, so read it back on GitHub"
  if ! command -v gh >/dev/null 2>&1; then
    if github_read_outcome_with_gh_axi && [ "$FM_PR_GITHUB_MERGED" = true ]; then
      return 0
    fi
    echo "error: could not read the GitHub pull request outcome after the merge attempt; $left" >&2
    return 1
  fi
  # Only a failed gh read falls back. A gh read that completes and reports the
  # pull request as neither merged nor queued is a concrete outcome, not a
  # missing one, so it keeps its own refusal. The gh-axi view cannot observe the
  # merge queue, so it can only turn this into a proved merge or into a refusal.
  github_read_outcome_with_gh && return 0
  if github_read_outcome_with_gh_axi && [ "$FM_PR_GITHUB_MERGED" = true ]; then
    return 0
  fi
  echo "error: could not read the GitHub pull request outcome after the merge attempt: the gh read failed and the gh-axi view could not prove the outcome either; $left" >&2
  return 1
}

# Read the effective merge-queue method for the observed base branch. The four
# situations the refusal has to keep apart - no queue rule, a rules response
# that could not be read, several rules that disagree, and a rule whose method
# this script does not recognise - are reported as a status rather than folded
# into one failure, because each one means something different to the operator.
FM_PR_GITHUB_QUEUE_METHOD=
FM_PR_GITHUB_QUEUE_METHODS=
FM_PR_GITHUB_QUEUE_STATUS=unreadable
github_read_queue_method() {
  local methods line candidate method='' count=0 branch_path
  local unrecognised=false conflicting=false api_err api_err_text
  FM_PR_GITHUB_QUEUE_METHOD=
  FM_PR_GITHUB_QUEUE_METHODS=
  FM_PR_GITHUB_QUEUE_STATUS=unreadable
  command -v gh >/dev/null 2>&1 || return 0
  [ -n "$FM_PR_GITHUB_BASE" ] || return 0
  branch_path=$(github_urlencode_path_segment "$FM_PR_GITHUB_BASE")
  api_err=$(mktemp "${TMPDIR:-/tmp}/fm-pr-merge-queue-rules.XXXXXX") || return 0
  if ! methods=$(gh api \
    --paginate "repos/$PR_OWNER/$PR_REPO/rules/branches/$branch_path" \
    --jq '.[] | select(.type == "merge_queue") | "merge_method=" + (.parameters.merge_method // "")' \
    2>"$api_err"); then
    api_err_text=$(cat "$api_err" 2>/dev/null)
    rm -f "$api_err"
    # A repository that cannot have branch rules cannot have a merge_queue
    # rule either, so that specific refusal resolves to no queue rather than
    # the generic unreadable status.
    if github_branch_rules_unavailable_on_plan "$api_err_text"; then
      FM_PR_GITHUB_QUEUE_STATUS=none
    fi
    return 0
  fi
  rm -f "$api_err"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in
      merge_method=*) candidate=${line#merge_method=} ;;
      *) return 0 ;;
    esac
    count=$((count + 1))
    case "$candidate" in
      MERGE|SQUASH|REBASE) ;;
      *) unrecognised=true ;;
    esac
    if [ -z "$FM_PR_GITHUB_QUEUE_METHODS" ] && [ "$count" -eq 1 ]; then
      FM_PR_GITHUB_QUEUE_METHODS=$candidate
    else
      case ",$FM_PR_GITHUB_QUEUE_METHODS," in
        *",$candidate,"*) ;;
        *)
          FM_PR_GITHUB_QUEUE_METHODS="$FM_PR_GITHUB_QUEUE_METHODS,$candidate"
          conflicting=true
          ;;
      esac
    fi
    method=$candidate
  done <<METHODS
$methods
METHODS
  if [ "$count" -eq 0 ]; then
    FM_PR_GITHUB_QUEUE_STATUS=none
  elif [ "$conflicting" = true ]; then
    FM_PR_GITHUB_QUEUE_STATUS=conflicting
  elif [ "$unrecognised" = true ]; then
    FM_PR_GITHUB_QUEUE_STATUS=unrecognised
  else
    FM_PR_GITHUB_QUEUE_STATUS=single
    FM_PR_GITHUB_QUEUE_METHOD=$method
  fi
}

record_pr_metadata() {
  if ! FM_PR_CHECK_MERGE=1 "$SCRIPT_DIR/fm-pr-check.sh" "$ID" "$URL"; then
    return 1
  fi
  grep -qxF "pr=$URL" "$META" || {
    echo "error: PR metadata recording failed" >&2
    return 1
  }
}

require_released_captain_hold() {
  local hold_status=0
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    "$SCRIPT_DIR/fm-captain-hold.sh" open "$ID" --distinguish-absent || hold_status=$?
  case "$hold_status" in
    0)
      echo "error: task $ID is still held for the captain; release it before merging" >&2
      return 1
      ;;
    1|3) return 0 ;;
    *)
      echo "error: could not determine whether task $ID is still held for the captain; refusing to merge" >&2
      return 1
      ;;
  esac
}

merge_refused() {  # <reason>
  echo "error: PR merge refused - $1" >&2
  return 1
}

readable_record() {  # <file>
  [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ]
}

# --- expected checks (the header's EXPECTED CHECKS) --------------------------

EXPECTED_CHECKS='[]'

# Whether the top home may have a file of expected checks. A config folder that
# cannot be searched may hold one.
expected_checks_may_exist() {  # <config folder>
  [ -e "$1" ] || [ -L "$1" ] || return 1
  [ -d "$1" ] && [ -x "$1" ] || return 0
  [ -e "$1/expected-checks" ] || [ -L "$1/expected-checks" ]
}

# Set EXPECTED_CHECKS to the checks that the top home expects for this repository,
# as entries of the set that github_read_required_contexts reads.
read_expected_checks() {
  local file answer repo
  fm_watches_top_home || { merge_refused "$FM_WATCHES_ERROR"; return 1; }
  expected_checks_may_exist "$FM_WATCHES_TOP/config" || return 0
  file="$FM_WATCHES_TOP/config/expected-checks"
  repo=$(printf '%s' "$PR_HOST/$PR_PATH" | tr '[:upper:]' '[:lower:]')
  # shellcheck disable=SC2016 # A jq program.
  if ! readable_record "$file" || ! answer=$(jq -Rsr --arg repo "$repo" '
      [split("\n") | to_entries[] | select(.value | test("^(#.*|\\s*)$") | not)
        | {line: (.key + 1)} + ((.value | select(test("[[:cntrl:]]") | not)
            | capture("^(?<repo>[^\\s/]+/[^\\s/]+/[^\\s/]+) (?<context>\\S(.*\\S)?)$")) // {})]
      | (map(select(.context == null))[0].line) as $bad
      | if $bad then "line \($bad)"
        else map(select(.repo | ascii_downcase == $repo) | {context, app_id: null}) | tojson end
    ' "$file" 2>/dev/null); then
    merge_refused "the expected checks $(fm_watches_quote "$file" 4096) cannot be read"
    return 1
  fi
  case "$answer" in
    line*)
      merge_refused "$answer of the expected checks $(fm_watches_quote "$file" 4096) is not \"<host>/<owner>/<repo> <check name>\""
      return 1
      ;;
  esac
  EXPECTED_CHECKS=$answer
}

# --- standing watches (the header's STANDING WATCHES) ------------------------

WATCH_RECORDS=
WATCH_WAIVED=false
WATCH_PINNED=false

watch_refused() {  # <reason>
  echo "error: PR merge refused - $1" >&2
  return 1
}

# The local step: read the watches of every home on this machine.
read_watches() {
  local off
  if fm_watches_top_home; then
    off="$FM_WATCHES_TOP/config/watch-block-off"
    if [ -f "$off" ]; then
      echo "note: the watch block is off ($(fm_watches_quote "$off" 4096))" >&2
      return 0
    fi
  fi
  fm_watches_read_all || { watch_refused "$FM_WATCHES_ERROR"; return 1; }
  WATCH_RECORDS=$FM_WATCHES_RECORDS
  if [ "${#FM_WATCHES_SKIPPED[@]}" -gt 0 ]; then
    printf 'note: watches of homes on other machines are not read from here:%s\n' \
      "$(printf ' %s;' "${FM_WATCHES_SKIPPED[@]}")" >&2
  fi
}

compare_watches() {  # <files, or empty>
  fm_watches_match "$WATCH_RECORDS" "$PR_HOST/$PR_PATH" "$FM_PR_GITHUB_BASE" "$URL" \
    "$FM_PR_MERGE_HEAD" "$1" || watch_refused "$FM_WATCHES_ERROR"
}

# The step with the forge: refuse unless every watch on this pull request is
# cleared at the verified head, or is the one that --allow-watch names.
require_cleared_watches() {
  local covering
  WATCH_WAIVED=false
  [ -n "$WATCH_RECORDS" ] || return 0
  compare_watches "" || return 1
  [ "$FM_WATCHES_RESULT" != no-record ] || return 0
  if [ "$FM_PR_GITHUB_AUTO_REQUESTED" = true ]; then
    watch_refused "auto-merge is refused for $URL: a standing watch covers its base branch or names it, and an armed merge can land a later commit that nobody compared; merge it without --auto"
    return 1
  fi
  if [ "$FM_WATCHES_RESULT" = files-needed ]; then
    covering=$FM_WATCHES_COVERING
    [ -n "$WATCH_WORK" ] || WATCH_WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-pr-merge-watches.XXXXXX") \
      || { watch_refused "no temporary folder could be made for the changed files"; return 1; }
    FM_WATCHES_DEADLINE=$(($(date +%s) + 60))
    fm_watches_pr_files "$PR_HOST/$PR_PATH" "$PR_NUMBER" "$FM_PR_MERGE_HEAD" "$FM_PR_GITHUB_BASE" "$WATCH_WORK/files" \
      || { watch_refused "$FM_WATCHES_ERROR, and $covering watches cover this branch"; return 1; }
    compare_watches "$WATCH_WORK/files" || return 1
  fi
  [ "$FM_WATCHES_RESULT" != no-match ] || return 0
  judge_watches || return 1
  # What was cleared or waived is this head only.
  EXPECTED_HEAD=$FM_PR_MERGE_HEAD
  WATCH_PINNED=true
}

# Judge FM_WATCHES_MATCHES. A home's name need not be unique, so --allow-watch
# waives nothing when two homes keep a watch under the name that it gives.
judge_watches() {
  local answer refusals
  # shellcheck disable=SC2016 # A jq program.
  answer=$(jq -r --arg allow "$ALLOW_WATCH" --arg head "$FM_PR_MERGE_HEAD" --arg repo "$PR_HOST/$PR_PATH" \
    "$FM_WATCHES_JQ"'
      map(select("\(.home)/\(.id)" == $allow)) as $named
      | ([$named[].dir] | unique | length) as $homes
      | map(select(.cleared | not)) as $open
      | (if $homes == 1 then $open - $named else $open end) as $left
      | (($open | length) > ($left | length)),
        ($left[] | "  - watch \(.home)/\(.id), trigger \(.k), is not cleared at head \($head)",
          (if .files == [] then empty else "    changed: \(.files[:5] | map(quoted) | join(", "))"
            + (if (.files | length) > 5 then " and \((.files | length) - 5) more" else "" end) end),
          (if .last == null then empty else "    last clear for this pull request: \(.last) "
            + "(https://\($repo)/compare/\(.last)...\($head))" end),
          "    kept in \(.dir | ascii); ask that home to read this change and clear it",
          "    --allow-watch \(.home)/\(.id) is only for the captain\u0027s own word "
            + "that names this pull request and this watch"),
        (if $left == [] or $homes < 2 then empty
         else "  - --allow-watch \($allow) names watches of \($homes) homes, so it waives none" end)
    ' <<< "$FM_WATCHES_MATCHES" 2>/dev/null) \
    || { watch_refused "the watches on this pull request could not be judged"; return 1; }
  WATCH_WAIVED=${answer%%$'\n'*}
  refusals=${answer#"$WATCH_WAIVED"}
  [ -n "$refusals" ] || return 0
  printf 'error: refusing to merge %s%s\n' "$URL" "$refusals" >&2
  return 1
}

append_private_line() {  # <file> <line>
  [ ! -L "$1" ] && { [ -f "$1" ] || [ ! -e "$1" ]; } \
    && (umask 077; printf '%s\n' "$2" >> "$1") 2>/dev/null
}

# Write the use of --allow-watch down before the forge gets a write.
record_watch_override() {
  local log="${FM_DATA_OVERRIDE:-$FM_HOME/data}/watch-overrides.jsonl" line
  [ "$WATCH_WAIVED" = true ] || return 0
  # shellcheck disable=SC2016 # A jq program.
  if line=$(jq -cn --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg task "$ID" --arg pr "$URL" \
    --arg head "$FM_PR_MERGE_HEAD" --arg watch "$ALLOW_WATCH" '$ARGS.named') \
    && append_private_line "$log" "$line"; then
    return 0
  fi
  watch_refused "the use of --allow-watch could not be written down in $(fm_watches_quote "$log" 4096)"
}

# --- merges without a task (the header's WITHOUT A TASK) ----------------------

# Whether the text on stdin has the URL of this pull request. GitHub reads owner
# and repository without regard to capitals, and no digit may follow the number.
names_this_pull_request() {
  grep -qiE "$(printf '%s' "$PR_HOST/$PR_PATH/pull/$PR_NUMBER" | sed 's/\./\\./g')([^0-9]|\$)"
}

# Two homes can be asked for the same pull request, so the lock is the top home's.
hold_no_task_lock() {
  local name lock
  fm_watches_top_home || { merge_refused "$FM_WATCHES_ERROR"; return 1; }
  name=$(printf '%s' "$PR_HOST/$PR_PATH/$PR_NUMBER" | tr '[:upper:]' '[:lower:]' | tr / _)
  lock="$FM_WATCHES_TOP/state/.merge-no-task-$name.lock"
  fm_lock_acquire_wait "$lock" --refuse-unreapable \
    || { merge_refused "the lock $lock could not be taken"; return 1; }
  MERGE_CONTROL_LOCK=$lock
}

project_registry() {  # [<name>]
  FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-project-mode.sh" --registered "$@" 2>/dev/null
}

# Print the repository that is the origin of the clone in a folder. A plain folder
# would answer for the clone that it lies in, so it is none.
origin_repository() {  # <folder>
  local top url
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) && [ "$top" -ef "$1" ] || return 0
  url=$(git -C "$1" remote get-url origin 2>/dev/null) || return 0
  fm_role_remote_identity "$url" "$1" nolocal
}

require_registered_project() {
  local wanted own own_registered=0 registered name repository uncompared=''
  local projects="${FM_PROJECTS_OVERRIDE:-$FM_HOME/projects}"
  wanted=$(printf '%s' "$PR_HOST/$PR_PATH" | tr '[:upper:]' '[:lower:]')
  own=$(basename "$FM_HOME")
  project_registry "$own" || own_registered=$?
  if [ "$own_registered" -gt 1 ] || ! registered=$(project_registry); then
    merge_refused "the project registry ${FM_DATA_OVERRIDE:-$FM_HOME/data}/projects.md is missing or cannot be read"
    return 1
  fi
  if [ "$own_registered" -eq 0 ]; then
    [ "$(origin_repository "$FM_HOME")" != "$wanted" ] || return 0
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    repository=$(origin_repository "$projects/$name")
    [ "$repository" != "$wanted" ] || return 0
    [ -n "$repository" ] || uncompared="${uncompared:+$uncompared, }$name"
  done <<< "$registered"
  merge_refused "$PR_HOST/$PR_PATH is not the repository of a project registered in this home (data/projects.md)${uncompared:+; not compared, for want of a clone with an origin: $uncompared}"
}

# Print the pull request that a task has recorded, and the one that its status log
# reports as ready, which the registration scan reads for the same kinds of task.
pull_requests_of_task() {  # <state folder> <task id>
  local meta="$1/$2.meta" status="$1/$2.status"
  readable_record "$meta" || { merge_refused "the task record $meta cannot be read"; return 1; }
  sed -n 's/^pr=//p' "$meta"
  case "$(sed -n 's/^kind=//p' "$meta" | tail -1)" in
    secondmate | scout) return 0 ;;
  esac
  [ -e "$status" ] || [ -L "$status" ] || return 0
  readable_record "$status" || { merge_refused "the status log $status cannot be read"; return 1; }
  fm_dod_reported_pr_url "$status" || true
}

# Refuse when a task record in one state folder names this pull request.
refuse_recorded_in() {  # <state folder>
  local meta id found
  [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ] \
    || { merge_refused "the task records in $1 cannot be read"; return 1; }
  for meta in "$1"/*.meta; do
    [ -e "$meta" ] || [ -L "$meta" ] || continue
    id=$(basename "$meta" .meta)
    found=$(pull_requests_of_task "$1" "$id") || return 1
    ! names_this_pull_request <<< "$found" || {
      merge_refused "task $id of the home ${1%/state} names $URL; merge it under that task: fm-pr-merge.sh $id $URL"
      return 1
    }
  done
}

refuse_recorded_pull_request() {
  local state
  fm_watches_skipped || {
    merge_refused "the task records of this machine cannot be read: ${FM_WATCHES_ERROR#the watches of this machine cannot be listed: }"
    return 1
  }
  if [ "${#FM_WATCHES_SKIPPED[@]}" -gt 0 ]; then
    printf 'note: task records of homes on other machines are not read from here:%s\n' \
      "$(printf ' %s;' "${FM_WATCHES_SKIPPED[@]}")" >&2
  fi
  refuse_recorded_in "$STATE" || return 1
  for state in "${FM_LOCAL_FIRSTMATE_STATES[@]:1}"; do
    [ "$state" -ef "$STATE" ] || refuse_recorded_in "$state" || return 1
  done
}

# Print the ids of the open rows held for the captain, from a listing on stdin
# whose first line counts its rows. A listing that is not whole fails.
captain_held_rows() {
  awk -F, '
    NR == 1 { whole = /^count: [0-9]+$/; want = substr($0, 8) + 0; next }
    /^tasks\[[0-9]+\]\{id,state,.*,hold_kind\}:$/ { rows = 1; next }
    !/^  / { rows = 0 }
    rows { seen++; if ($2 != "done" && $NF == "captain") print $1 }
    END { exit !(whole && seen + 0 == want) }'
}

refuse_held_pull_request() {
  local data="${FM_DATA_OVERRIDE:-$FM_HOME/data}" unread="the backlog of this home cannot be read" listing held id row
  if ! data=$(fm_backlog_data_absolute "$data") || ! fm_backlog_source_present "$data" "$data" \
    || ! listing=$(FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-tasks-axi.sh" list --fields hold_kind --limit 100000 2>/dev/null) \
    || ! held=$(captain_held_rows <<< "$listing"); then
    merge_refused "$unread"
    return 1
  fi
  for id in $held; do
    row=$(FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-tasks-axi.sh" show "$id" --full 2>/dev/null) \
      || { merge_refused "$unread"; return 1; }
    ! names_this_pull_request <<< "$row" || {
      merge_refused "the backlog row $id is held for the captain and names $URL; that question comes first"
      return 1
    }
  done
}

refuse_fork() {
  local answer
  answer=$(gh pr view "$URL" --json isCrossRepository --jq .isCrossRepository 2>/dev/null) || answer=
  case "$answer" in
    false) return 0 ;;
    true) merge_refused "$URL comes from a fork" ;;
    *) merge_refused "whether $URL comes from a fork cannot be read" ;;
  esac
}

record_merge_without_task() {
  local log="${FM_DATA_OVERRIDE:-$FM_HOME/data}/merges-without-task.jsonl" line
  # shellcheck disable=SC2016 # A jq program.
  if line=$(jq -cn --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg pr "$URL" --arg head "$FM_PR_MERGE_HEAD" \
    --arg method "${FM_PR_GITHUB_CALLER_METHOD:-squash}" --arg checks "$FM_PR_GITHUB_CHECKS" \
    --argjson attended true '$ARGS.named') \
    && append_private_line "$log" "$line"; then
    return 0
  fi
  merge_refused "the merge without a task could not be written down in $(fm_watches_quote "$log" 4096)"
}

FM_PR_MERGE_AUTHORITY=
# The authority read. bin/fm-merge-authority-lib.sh owns what the away-posture
# record's presence means; this function owns what a merge run may do about it,
# so the answer the merge poll later tags its ledger row with is the same answer
# resolved here. An unreadable record refuses rather than being skipped.
resolve_merge_authority() {
  FM_PR_MERGE_AUTHORITY=
  if fm_merge_authority_resolve "$FM_HOME" "$STATE" "$META" "$ID"; then
    FM_PR_MERGE_AUTHORITY=$FM_MERGE_AUTHORITY
    return 0
  fi
  echo "error: PR merge refused - the away-posture record could not be read; nothing was merged" >&2
  return 1
}

# Take the away record's own lock (bin/fm-afk-contract.sh owns it) so that
# record cannot be published, replaced, or archived between the authority read
# below and the forge command that acts on it. Refuses without the lock: a merge
# on authority nothing is holding still is exactly what this closes. This is the
# only path that holds both the per-task control lock and the away-record lock,
# and it always takes them in that order; the away-record side takes only its own
# lock, so the pair cannot deadlock.
hold_away_record_for_merge() {
  fm_afk_contract_lock_hold "$STATE" && return 0
  echo "error: PR merge refused - the away-posture record could not be locked for the merge; nothing was merged" >&2
  return 1
}

# Refuse one attended-only way (the header's ATTENDED-ONLY) unless the captain is
# known to be present.
require_captain_present_for() {  # <way> <what holds while the captain is away>
  fm_afk_contract_captain_present "$FM_HOME" "$STATE" && return 0
  if [ "$FM_AFK_CONTRACT_PRESENCE" = away ]; then
    echo "error: $1 is attended-only; while $FM_AFK_CONTRACT_PRESENCE_REASON $2" >&2
  else
    echo "error: $1 is attended-only; whether the captain is away cannot be known because $FM_AFK_CONTRACT_PRESENCE_REASON; nothing was merged" >&2
  fi
  return 1
}

require_current_away_authority() {
  FM_PR_AWAY_POSTURE=false
  if fm_afk_contract_away_present "$STATE"; then
    FM_PR_AWAY_POSTURE=true
  fi
  if [ "$PROVIDER" = github ] && [ "$FM_PR_GITHUB_AUTO_REQUESTED" = true ]; then
    require_captain_present_for --auto \
      "only a synchronous merge may run under its authority lock" || return 2
  fi
  if [ "$PROVIDER" = gitlab ] \
    && { [ "$FM_PR_GITLAB_ASYNC_REQUESTED" = true ] || [ "$FM_PR_GITLAB_ASYNC_CONFIGURED" = true ]; }; then
    require_captain_present_for "GitLab auto-merge" \
      "only an immediate merge may run under its authority lock" || return 2
  fi
  fm_lease_forbid_branch "PR merge (fm-pr-merge)" --away-relocated
  if [ "$NO_TASK" = true ]; then
    require_captain_present_for --no-task "only a pull request with a task record may be merged" || return 2
    return 0
  fi
  resolve_merge_authority || return 1
  if [ "${#ALLOW_RED[@]}" -gt 0 ]; then
    require_captain_present_for --allow-red "the green check is absolute" || return 2
  fi
  if [ "${#ALLOW_MISSING[@]}" -gt 0 ]; then
    require_captain_present_for --allow-missing "every required check must report" || return 2
  fi
  if [ "$ALLOW_NO_PIPELINE" = true ]; then
    require_captain_present_for --allow-no-pipeline \
      "a GitLab merge requires a successful head pipeline" || return 2
  fi
  if [ -n "$ALLOW_WATCH" ]; then
    require_captain_present_for --allow-watch \
      "a watch must be cleared by the home that keeps it" || return 2
  fi
}

persist_accepted_merge_authority() {
  local status=0
  MERGE_META_LOCK=$(fm_meta_lock_path "$META") || return 1
  fm_lock_acquire_wait "$MERGE_META_LOCK" || return 1
  fm_merge_authority_persist "$STATE" "$ID" "$META" \
    "$PROVIDER" "$PR_HOST" "$PR_PATH" "$PR_NUMBER" "$FM_PR_MERGE_AUTHORITY" \
    || status=1
  fm_lock_release "$MERGE_META_LOCK" || status=1
  MERGE_META_LOCK=
  if [ "$status" -eq 0 ]; then
    return 0
  fi
  printf 'actionable: the forge accepted the merge request for %s but its merge authority could not be persisted; the merge poll remains armed\n' \
    "$URL" >&2
  return 1
}

# While away, a merge proceeds only when the base branch's rules prove no
# merge queue, because a queued merge can land after its away authority
# lapses with the record's archive. A repository whose
# plan does not expose branch rules at all (GitHub's "Upgrade to GitHub Pro or
# make this repository public" 403) proves that on its own, since such a
# repository cannot have a merge_queue rule either; see
# github_read_queue_method, which resolves that specific 403 to status=none.
# Every other failure to read the queue state (auth, rate limit, network, a
# 404, or an unrelated 403) stays unreadable and refuses the merge. The merge
# stays synchronous (--auto is refused earlier) and every other gate still
# applies.
refuse_github_queue_while_away() {
  [ "$FM_PR_AWAY_POSTURE" = true ] || return 0
  # Accepted confused-agent-grade limitation, as in bin/fm-lease-lib.sh, not an
  # oversight: a queue rule or PR base change after this preflight can still
  # enqueue the merge, which can land after its away authority lapses.
  github_read_queue_method
  [ "$FM_PR_GITHUB_QUEUE_STATUS" = none ] && return 0
  echo "error: GitHub merge refused while away because the base branch's merge-queue state does not prove an immediate merge; nothing was handed to the forge" >&2
  return 2
}

require_recorded_pr_identity() {
  local existing
  existing=$(grep '^pr=' "$META" | tail -1 | cut -d= -f2- || true)
  [ -n "$existing" ] || return 0
  [ "$existing" = "$URL" ] && return 0
  # Parsed in a subshell so FM_PR_* stays the new URL's identity for every
  # caller after this gate; only the already-notified verdict escapes.
  if ( fm_pr_url_parse "$existing" \
    && fm_pr_poll_merge_already_notified "$STATE" "$ID" \
      "$FM_PR_PROVIDER" "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER" ); then
    return 0
  fi
  echo "error: task $ID is bound to $existing, not $URL" >&2
  return 1
}

FM_PR_GITHUB_MERGE_ACCEPTED=false
FM_PR_GITHUB_CALLER_METHOD=

# The single gate every statement about what the forge accepted, armed, or
# reported has to pass. A merge command that failed accepted nothing, so no
# such statement may be made on its path, and routing them all through one
# predicate keeps a later one from being written without the gate.
github_merge_command_succeeded() {
  [ "$FM_PR_GITHUB_MERGE_ACCEPTED" = true ]
}

github_report_forge_output() {
  local output=$1 line
  github_merge_command_succeeded || return 0
  [ -n "$output" ] || return 0
  echo "error: the merge command's own output follows, quoted; it is the forge CLI's report, not this script's verdict:" >&2
  while IFS= read -r line; do
    printf 'error: > %s\n' "$line" >&2
  done <<OUTPUT
$output
OUTPUT
}

github_state_is_open() {
  case "$FM_PR_GITHUB_STATE" in
    [oO][pP][eE][nN]) return 0 ;;
    *) return 1 ;;
  esac
}

# Whether the caller's own named method is the one the queue is configured for,
# compared without regard to the spelling either side happens to use.
github_caller_method_is() {
  case "$FM_PR_GITHUB_CALLER_METHOD" in
    [mM][eE][rR][gG][eE]) [ "$1" = merge ] ;;
    [sS][qQ][uU][aA][sS][hH]) [ "$1" = squash ] ;;
    [rR][eE][bB][aA][sS][eE]) [ "$1" = rebase ] ;;
    *) return 1 ;;
  esac
}

github_report_queue_rules() {
  local queue_method methods_display
  if [ "$FM_PR_AWAY_POSTURE" = true ]; then
    printf 'error: the direct merge did not land while the away-posture record exists; merge-queue retry flags are unavailable because a queued merge would outlive its authority\n' >&2
    return 0
  fi
  github_read_queue_method
  case "$FM_PR_GITHUB_QUEUE_STATUS" in
    single)
      case "$FM_PR_GITHUB_QUEUE_METHOD" in
        MERGE) queue_method=merge ;;
        SQUASH) queue_method=squash ;;
        REBASE) queue_method=rebase ;;
      esac
      if github_merge_command_succeeded \
        && [ "$FM_PR_GITHUB_AUTO_REQUESTED" = true ] \
        && github_caller_method_is "$queue_method"; then
        printf 'error: this run refuses even though the request for %s was accepted with the exact flags base branch %s requires (--auto --%s): the pull request has still not entered the merge queue, so no landed or queued outcome is proven; re-check the pull request'"'"'s merge queue state before retrying\n' \
          "$URL" "$FM_PR_GITHUB_BASE" "$queue_method" >&2
      elif [ "$NO_TASK" = true ]; then
        printf 'error: base branch %s requires the merge queue, which --no-task does not use\n' "$FM_PR_GITHUB_BASE" >&2
      else
        printf 'error: base branch %s requires the merge queue; retry with: %s %s %s --attended-override -- --auto --%s\n' \
          "$FM_PR_GITHUB_BASE" "$0" "$ID" "$URL" "$queue_method" >&2
      fi
      ;;
    conflicting)
      printf 'error: base branch %s has conflicting merge queue methods (%s); exact retry flags are ambiguous\n' \
        "$FM_PR_GITHUB_BASE" "${FM_PR_GITHUB_QUEUE_METHODS//,/, }" >&2
      ;;
    unrecognised)
      methods_display=${FM_PR_GITHUB_QUEUE_METHODS//,/, }
      [ -n "$methods_display" ] || methods_display='<none reported>'
      printf 'error: base branch %s requires the merge queue, but its configured merge method (%s) is not one this script recognises, so exact retry flags cannot be named\n' \
        "$FM_PR_GITHUB_BASE" "$methods_display" >&2
      ;;
    unreadable)
      printf 'error: the branch rules for base branch %s could not be read, so a merge queue requirement can be neither confirmed nor ruled out here\n' \
        "${FM_PR_GITHUB_BASE:-<unknown>}" >&2
      ;;
  esac
}

github_report_unmerged_outcome() {
  printf 'error: GitHub merge outcome was not successful: state=%s, merged=%s, isInMergeQueue=%s\n' \
    "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED" >&2
  if ! github_state_is_open || [ "$FM_PR_GITHUB_MERGED" != false ] \
    || [ "$FM_PR_GITHUB_QUEUED" = true ]; then
    return 0
  fi
  if [ "$FM_PR_GITHUB_AUTO_REQUESTED" = true ]; then
    if github_merge_command_succeeded; then
      printf 'error: auto-merge was requested and armed for %s, but nothing is merged or in the merge queue yet, so this run refuses instead of reporting an unproved merge\n' \
        "$URL" >&2
    else
      printf 'error: auto-merge was requested for %s, but the merge command itself failed, so nothing was enabled, merged or queued\n' \
        "$URL" >&2
    fi
  fi
  if [ "$FM_PR_GITHUB_QUEUE_OBSERVED" != true ]; then
    if [ "$FM_PR_AWAY_POSTURE" = true ]; then
      printf 'error: the synchronous merge did not land while the away-posture record exists; no asynchronous merge or queue retry is available under away authority\n' >&2
    else
      printf 'error: the merge queue could not be observed for %s because the queue-aware read was unavailable, so a pull request already in the merge queue cannot be told apart from one that never entered it; re-check the pull request'"'"'s merge queue state before retrying\n' \
        "$URL" >&2
    fi
    return 0
  fi
  github_report_queue_rules
}

gitlab_confirm_merged() {
  local json state
  if ! json=$(GITLAB_HOST="$FM_PR_HOST" glab mr view "$PR_NUMBER" \
    -R "$PROJECT_URL" -F json 2>/dev/null) || [ -z "$json" ]; then
    printf 'actionable: GitLab accepted the merge request for %s but its landed state could not be confirmed; the merge poll remains armed\n' \
      "$URL" >&2
    return 2
  fi
  if ! state=$(printf '%s' "$json" | jq -r \
    'if type == "object" and (.state | type == "string") then .state else error("invalid state") end' \
    2>/dev/null); then
    printf 'actionable: GitLab accepted the merge request for %s but its landed state could not be confirmed; the merge poll remains armed\n' \
      "$URL" >&2
    return 2
  fi
  [ "$state" = merged ]
}

# Unlike gh and glab, "tea api" reports an HTTP-level failure (a rejected or
# malformed merge request included) with exit status 0 and the error only in
# the response body, verified empirically against a real Forgejo instance. So
# this confirmation is not a bonus corroboration of an already-trusted exit
# code the way gitlab_confirm_merged's is: it is the only reliable signal that
# a Forgejo merge landed at all.
forgejo_confirm_merged() {
  local json merged
  if ! json=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
    "/repos/{owner}/{repo}/pulls/$PR_NUMBER" 2>/dev/null) || [ -z "$json" ]; then
    return 2
  fi
  if ! merged=$(printf '%s' "$json" | jq -r \
    'if type == "object" and (.merged | type == "boolean") then .merged else error("invalid merged field") end' \
    2>/dev/null); then
    return 2
  fi
  [ "$merged" = true ]
}

# Record before either forge call. This arms the merge poll without claiming a
# landed outcome, so even a provider read failure after a real merge cannot
# leave teardown without the PR identity it needs to verify the result.
away_status=0
require_current_away_authority || away_status=$?
[ "$away_status" -eq 0 ] || exit "$away_status"
if [ "$NO_TASK" = false ]; then
  require_recorded_pr_identity || exit 1
  record_pr_metadata || exit 1
  require_released_captain_hold || exit 1
else
  hold_no_task_lock || exit 1
  require_registered_project || exit 1
  refuse_recorded_pull_request || exit 1
  refuse_held_pull_request || exit 1
fi
read_watches || exit 1
[ "$PROVIDER" != github ] || read_expected_checks || exit 1

# Accepted confused-agent-grade limitation, as in bin/fm-lease-lib.sh, not an
# oversight: if this lock-owning shell dies while its gh or glab child lives,
# stale-owner recovery can release the record for archive or replacement and
# the orphaned forge child can still merge on the lapsed away authority.
case "$PROVIDER" in
  github)
    [ "$NO_TASK" = false ] || refuse_fork || exit 1
    merge_output=
    merge_args=()
    if ! caller_has_merge_method "$@"; then
      merge_args=(--squash)
    fi
    github_add_squash_summary "$@"
    FM_PR_GITHUB_CALLER_METHOD=$(caller_merge_method "$@")
    # mergeable reads UNKNOWN for a short while after a push or base-branch
    # change while GitHub recomputes it; retry a bounded number of times,
    # re-reading and re-checking every live condition on each attempt, rather
    # than refusing a pull request that is simply still being computed. The
    # delay is capped at 0-10 seconds so the wait stays short under the lock.
    mergeable_retry_delay=${FM_PR_GITHUB_MERGEABLE_RETRY_DELAY:-3}
    case "$mergeable_retry_delay" in
      [0-9] | 10) ;;
      *) mergeable_retry_delay=3 ;;
    esac
    mergeable_attempt=1
    while :; do
      mergeable_status=0
      github_verify_mergeable || mergeable_status=$?
      if [ "$mergeable_status" -eq 0 ]; then
        break
      fi
      if [ "$mergeable_status" -ne 3 ] || [ "$mergeable_attempt" -ge 5 ]; then
        break
      fi
      sleep "$mergeable_retry_delay"
      mergeable_attempt=$((mergeable_attempt + 1))
    done
    if [ "$mergeable_status" -ne 0 ]; then
      if [ "$mergeable_status" -eq 3 ]; then
        printf 'error: mergeability for %s is still being computed by GitHub; retry shortly\n' "$URL" >&2
      fi
      exit 1
    fi
    require_cleared_watches || exit 1
    # The away record is locked first, so this last presence and authority read
    # and the forge command below share one live-owner critical section.
    hold_away_record_for_merge || exit 1
    away_status=0
    require_current_away_authority || away_status=$?
    [ "$away_status" -eq 0 ] || exit "$away_status"
    refuse_github_queue_while_away || exit 2
    if [ "$FM_PR_GITHUB_BEHIND" = true ]; then
      if [ "$UPDATE_BRANCH" != true ]; then
        echo "error: $URL is behind its base; updating its source branch requires explicit --update-branch consent on this authorized merge request (the update remains if new checks prevent merging)" >&2
        exit 1
      fi
      [ "$WATCH_PINNED" = false ] \
        || echo "note: updating the branch makes a new head, which needs a new clear of its watches" >&2
      record_watch_override || exit 1
      github_update_behind_branch || exit 1
      require_cleared_watches || exit 1
    fi
    record_watch_override || exit 1
    [ "$NO_TASK" = false ] || record_merge_without_task || exit 1
    merge_status=0
    merge_output=$(gh pr merge "$PR_NUMBER" --repo "$PR_OWNER/$PR_REPO" \
      --match-head-commit "$FM_PR_MERGE_HEAD" \
      "${merge_args[@]+"${merge_args[@]}"}" "$@" 2>&1) || merge_status=$?
    if [ "$merge_status" -eq 0 ]; then
      FM_PR_GITHUB_MERGE_ACCEPTED=true
      [ "$NO_TASK" = true ] || persist_accepted_merge_authority || exit 1
      fm_afk_contract_lock_release || true
      fm_lock_release "$MERGE_CONTROL_LOCK" || true
      MERGE_CONTROL_LOCK=
    else
      fm_afk_contract_lock_release || true
      fm_lock_release "$MERGE_CONTROL_LOCK" || true
      MERGE_CONTROL_LOCK=
      [ -z "$merge_output" ] || printf '%s\n' "$merge_output" >&2
      if github_read_outcome; then
        if [ "$FM_PR_GITHUB_MERGED" != true ] && [ "$FM_PR_GITHUB_QUEUED" != true ]; then
          github_report_unmerged_outcome
        else
          printf 'actionable: the merge command for %s failed, but the pull request reads back as state=%s, merged=%s, isInMergeQueue=%s\n' \
            "$URL" "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED" >&2
        fi
      fi
      exit "$merge_status"
    fi
    if ! github_read_outcome; then
      github_report_forge_output "$merge_output"
      exit 1
    fi
    if [ "$FM_PR_GITHUB_MERGED" = true ]; then
      printf 'verified: %s is merged (state=%s, merged=%s, isInMergeQueue=%s)\n' \
        "$URL" "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED"
    elif [ "$FM_PR_GITHUB_QUEUED" = true ]; then
      printf 'verified: %s is queued (state=%s, merged=%s, isInMergeQueue=%s)\n' \
        "$URL" "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED"
      exit 0
    else
      github_report_forge_output "$merge_output"
      github_report_unmerged_outcome
      exit 1
    fi
    ;;
  gitlab)
    gitlab_verify_mergeable || exit 1
    # --sha binds the merge to the head this run verified, so a push that lands
    # in between is refused by GitLab instead of merged unverified. --yes only
    # skips the interactive confirmation, which no supervised run can answer;
    # the conditions above are what authorize the merge.
    require_cleared_watches || exit 1
    # The away record is locked first, so this last presence and authority read
    # and the forge command below share one live-owner critical section.
    hold_away_record_for_merge || exit 1
    away_status=0
    require_current_away_authority || away_status=$?
    [ "$away_status" -eq 0 ] || exit "$away_status"
    merge_status=0
    gitlab_merge_args=()
    if [ "$FM_PR_AWAY_POSTURE" = true ]; then
      gitlab_merge_args=(--auto-merge=false)
    fi
    record_watch_override || exit 1
    GITLAB_HOST="$FM_PR_HOST" glab mr merge "$PR_NUMBER" -R "$PROJECT_URL" \
      --sha "$FM_PR_MERGE_HEAD" --yes "$@" "${gitlab_merge_args[@]+"${gitlab_merge_args[@]}"}" || merge_status=$?
    if [ "$merge_status" -ne 0 ]; then
      fm_afk_contract_lock_release || true
      fm_lock_release "$MERGE_CONTROL_LOCK" || true
      MERGE_CONTROL_LOCK=
      exit "$merge_status"
    fi
    persist_accepted_merge_authority || exit 1
    fm_afk_contract_lock_release || true
    fm_lock_release "$MERGE_CONTROL_LOCK" || true
    MERGE_CONTROL_LOCK=
    gitlab_confirm_rc=0
    gitlab_confirm_merged || gitlab_confirm_rc=$?
    [ "$gitlab_confirm_rc" -eq 0 ] || exit 0
    ;;
  forgejo)
    forgejo_reject_unsupported_args "$@" || exit 1
    forgejo_method=$(caller_merge_method "$@")
    [ -n "$forgejo_method" ] || forgejo_method=$(forgejo_default_merge_style) || exit 1
    forgejo_verify_mergeable || exit 1
    require_cleared_watches || exit 1
    # The away record is locked first, so this last presence and authority
    # read and the forge command below share one live-owner critical section.
    hold_away_record_for_merge || exit 1
    away_status=0
    require_current_away_authority || away_status=$?
    [ "$away_status" -eq 0 ] || exit "$away_status"
    record_watch_override || exit 1
    # head_commit_id binds the merge to the head this run verified: Forgejo's
    # REST API rejects a mismatched value with "head out of date" (verified
    # against a real instance), matching --match-head-commit/--sha above. tea
    # exposes no such flag on its own merge subcommand, so the API is called
    # directly through "tea api" instead.
    merge_output=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
      -X POST "/repos/{owner}/{repo}/pulls/$PR_NUMBER/merge" \
      -f "Do=$forgejo_method" -f "head_commit_id=$FM_PR_MERGE_HEAD" 2>&1) || true
    # "tea api" reports an HTTP-level failure with exit status 0 (also
    # verified against a real instance), so that output is kept only for the
    # failure report below; the merge is judged solely by reading the pull
    # request back through forgejo_confirm_merged. Only an unreadable read-back
    # (status 2) is retried, a bounded number of times, so a transient read
    # failure after a landed merge is not reported as unmerged; a definite
    # merged=false stops at once.
    forgejo_confirm_attempt=1
    while :; do
      forgejo_confirm_rc=0
      forgejo_confirm_merged || forgejo_confirm_rc=$?
      [ "$forgejo_confirm_rc" -eq 2 ] && [ "$forgejo_confirm_attempt" -lt 5 ] || break
      sleep 1
      forgejo_confirm_attempt=$((forgejo_confirm_attempt + 1))
    done
    if [ "$forgejo_confirm_rc" -ne 0 ]; then
      fm_afk_contract_lock_release || true
      fm_lock_release "$MERGE_CONTROL_LOCK" || true
      MERGE_CONTROL_LOCK=
      [ -z "$merge_output" ] || printf 'error: > %s\n' "$merge_output" >&2
      echo "error: Forgejo did not confirm $URL as merged" >&2
      exit 1
    fi
    persist_accepted_merge_authority || exit 1
    fm_afk_contract_lock_release || true
    fm_lock_release "$MERGE_CONTROL_LOCK" || true
    MERGE_CONTROL_LOCK=
    ;;
  *)
    echo "error: invalid PR merge request" >&2
    exit 2
    ;;
esac

# The outcome is recorded and reported upward by task id, which is not there.
[ "$NO_TASK" = false ] || exit 0

# Reached only after the forge confirmed the merge landed: set -e exits on a
# refused or failed merge above, and a queued forge merge exits without an
# outcome while its existing poll remains armed.
outcome_rc=0
fm_merge_outcome_report "$FM_HOME" "$STATE" "$ID" "$URL" self \
  "${FM_PR_MERGE_AUTHORITY:-}" || outcome_rc=$?
case "$outcome_rc" in
  0) ;;
  3)
    printf 'actionable: merged %s but could not report it upward: this home has no readable secondmate identity or parent binding (.fm-secondmate-home, .fm-secondmate-parent)\n' \
      "$URL" >&2
    ;;
  *)
    printf 'actionable: merged %s but could not record the outcome for supervision\n' "$URL" >&2
    ;;
esac
