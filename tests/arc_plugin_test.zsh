#!/usr/bin/env zsh
# Test suite for arc.plugin.zsh
# Run: zsh tests/arc_plugin_test.zsh

set -uo pipefail

# --------------------------------------------------------------------------
# Test helpers
# --------------------------------------------------------------------------

pass=0 fail=0
assert_eq() { if [[ "$1" == "$2" ]]; then ((pass++)); else ((fail++)); echo "FAIL: $3 — expected '$2', got '$1'"; fi }
assert_empty() { if [[ -z "$1" ]]; then ((pass++)); else ((fail++)); echo "FAIL: $2 — expected empty, got '$1'"; fi }
assert_rc() { if (( $1 == $2 )); then ((pass++)); else ((fail++)); echo "FAIL: $3 — expected rc=$2, got rc=$1"; fi }

# --------------------------------------------------------------------------
# Setup: temp directory with fake .arc structure
# --------------------------------------------------------------------------

TMPDIR_ROOT=$(mktemp -d)
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

PLUGIN_DIR="${0:A:h:h}"  # parent of tests/

# Create a fake `arc` executable so `command arc` calls route through our mock.
# The script reads $ARC_MOCK_STATUS_FILE for "status --short" output and
# $ARC_MOCK_ROOT_FILE for "root" output.
export ARC_MOCK_STATUS_FILE="$TMPDIR_ROOT/mock_status"
export ARC_MOCK_ROOT_FILE="$TMPDIR_ROOT/mock_root"
touch "$ARC_MOCK_STATUS_FILE" "$ARC_MOCK_ROOT_FILE"

FAKE_ARC_BIN="$TMPDIR_ROOT/bin"
mkdir -p "$FAKE_ARC_BIN"
cat > "$FAKE_ARC_BIN/arc" <<'MOCK'
#!/usr/bin/env zsh
case "$1" in
  status)  cat "$ARC_MOCK_STATUS_FILE" 2>/dev/null; exit 0 ;;
  root)    cat "$ARC_MOCK_ROOT_FILE" 2>/dev/null; exit 0 ;;
  *)       exit 1 ;;
esac
MOCK
chmod +x "$FAKE_ARC_BIN/arc"
export PATH="$FAKE_ARC_BIN:$PATH"

# Build a fresh fake repo, returns the path
setup_repo() {
  local repo="$TMPDIR_ROOT/repo-$$-$RANDOM"
  mkdir -p "$repo/.arc/sequencer" "$repo/.arc/refs/remotes/arcadia"
  echo "$repo"
}

# --------------------------------------------------------------------------
# 1. Syntax check
# --------------------------------------------------------------------------

zsh -n "$PLUGIN_DIR/arc.plugin.zsh" 2>/dev/null; assert_rc $? 0 "syntax check (zsh -n)"

# --------------------------------------------------------------------------
# 2. Source the plugin in a controlled environment
# --------------------------------------------------------------------------

# Stub out prompt color variables so the plugin doesn't error
typeset -A fg_bold fg
fg_bold=(blue "" red "" green "" yellow "" cyan "")
fg=(red "" green "" yellow "" cyan "")
reset_color=""

# Provide a minimal arc_repo_root that we control per-test
FAKE_ROOT=""
function arc_repo_root() { echo "$FAKE_ROOT"; }

# Source the plugin (our fake arc on PATH handles `command arc` calls)
source "$PLUGIN_DIR/arc.plugin.zsh"

# Override arc_repo_root again (sourcing redefines it)
function arc_repo_root() { echo "$FAKE_ROOT"; }

# --------------------------------------------------------------------------
# 3. _arc_short_branch
# --------------------------------------------------------------------------

assert_eq "$(_arc_short_branch 'users/dkryaklin/FEAT-123')" "FEAT-123" \
  "_arc_short_branch strips users/<user>/ prefix"

assert_eq "$(_arc_short_branch 'trunk')" "trunk" \
  "_arc_short_branch keeps trunk unchanged"

assert_eq "$(_arc_short_branch 'users/alice/deep/path')" "deep/path" \
  "_arc_short_branch keeps nested path after user"

# --------------------------------------------------------------------------
# 4. _arc_read_head
# --------------------------------------------------------------------------

REPO=$(setup_repo); FAKE_ROOT="$REPO"

# 4a. Symbolic branch
echo 'Symbolic: "users/dkryaklin/FEAT-123"' > "$REPO/.arc/HEAD"
_arc_read_head "$REPO/.arc"
assert_eq "$_arc_head_type" "branch" "_arc_read_head symbolic → type=branch"
assert_eq "$_arc_head_value" "users/dkryaklin/FEAT-123" "_arc_read_head symbolic → value"

# 4b. Detached (commit id)
echo 'Id: "abc123def456"' > "$REPO/.arc/HEAD"
_arc_head_type="" _arc_head_value=""
_arc_read_head "$REPO/.arc"
assert_eq "$_arc_head_type" "detached" "_arc_read_head id → type=detached"
assert_eq "$_arc_head_value" "abc123def456" "_arc_read_head id → value"

# 4c. Missing HEAD file
rm "$REPO/.arc/HEAD"
_arc_read_head "$REPO/.arc" 2>/dev/null; assert_rc $? 1 "_arc_read_head missing file → rc=1"

# 4d. Garbage content
echo 'garbage line' > "$REPO/.arc/HEAD"
_arc_read_head "$REPO/.arc"; assert_rc $? 1 "_arc_read_head garbage → rc=1"

# --------------------------------------------------------------------------
# 5. _arc_has_remote
# --------------------------------------------------------------------------

REPO=$(setup_repo); FAKE_ROOT="$REPO"

# 5a. Remote ref exists
mkdir -p "$REPO/.arc/refs/remotes/arcadia/users/dkryaklin"
touch "$REPO/.arc/refs/remotes/arcadia/users/dkryaklin/FEAT-123"
_arc_has_remote "$REPO/.arc" "users/dkryaklin/FEAT-123"; assert_rc $? 0 "_arc_has_remote existing → rc=0"

# 5b. No remote ref
_arc_has_remote "$REPO/.arc" "users/dkryaklin/NOPE"; assert_rc $? 1 "_arc_has_remote missing → rc=1"

# --------------------------------------------------------------------------
# 6. arc_current_branch
# --------------------------------------------------------------------------

REPO=$(setup_repo); FAKE_ROOT="$REPO"

# 6a. On a branch
echo 'Symbolic: "users/dkryaklin/FEAT-123"' > "$REPO/.arc/HEAD"
assert_eq "$(arc_current_branch)" "FEAT-123" "arc_current_branch on branch"

# 6b. Detached + sequencer
echo 'Id: "abc123def456"' > "$REPO/.arc/HEAD"
mkdir -p "$REPO/.arc/sequencer"
cat > "$REPO/.arc/sequencer/commits" <<'EOF'
Type: TypeRebase
BranchName: "users/dkryaklin/FEAT-456"
EOF
assert_eq "$(arc_current_branch)" "FEAT-456" "arc_current_branch detached+sequencer"

# 6c. Detached, no sequencer
rm -f "$REPO/.arc/sequencer/commits"
assert_empty "$(arc_current_branch)" "arc_current_branch detached no sequencer"

# --------------------------------------------------------------------------
# 7. _arc_operation_mode
# --------------------------------------------------------------------------

REPO=$(setup_repo); FAKE_ROOT="$REPO"
mkdir -p "$REPO/.arc/sequencer"

# 7a. Rebase
echo 'Type: TypeRebase' > "$REPO/.arc/sequencer/commits"
assert_eq "$(_arc_operation_mode "$REPO/.arc")" ">R>" "_arc_operation_mode rebase"

# 7b. Cherry-pick
echo 'Type: TypeCherryPick' > "$REPO/.arc/sequencer/commits"
assert_eq "$(_arc_operation_mode "$REPO/.arc")" ">C<" "_arc_operation_mode cherry-pick"

# 7c. Merge
echo 'Type: TypeMerge' > "$REPO/.arc/sequencer/commits"
assert_eq "$(_arc_operation_mode "$REPO/.arc")" ">M<" "_arc_operation_mode merge"

# 7d. Revert
echo 'Type: TypeRevert' > "$REPO/.arc/sequencer/commits"
assert_eq "$(_arc_operation_mode "$REPO/.arc")" ">V<" "_arc_operation_mode revert"

# 7e. No sequencer file
rm -f "$REPO/.arc/sequencer/commits"
assert_empty "$(_arc_operation_mode "$REPO/.arc")" "_arc_operation_mode no file"

# 7f. Unknown type
echo 'Type: TypeBisect' > "$REPO/.arc/sequencer/commits"
assert_empty "$(_arc_operation_mode "$REPO/.arc")" "_arc_operation_mode unknown type"

# --------------------------------------------------------------------------
# 8. _arc_refresh_status
# --------------------------------------------------------------------------

# Force cache to expire before each sub-test
_reset_status_cache() {
  _arc_status_cache=""
  _arc_status_cache_time=0
  _arc_staged=0
  _arc_unstaged=0
  _arc_untracked=0
  _arc_conflicts=0
}

# Helper: write canned status to the mock file, reset cache, then refresh
_test_status() {
  _reset_status_cache
  printf '%s' "$1" > "$ARC_MOCK_STATUS_FILE"
  _arc_refresh_status
}

# 8a. Staged only: "M  file"
_test_status "M  file.txt"
assert_eq "$_arc_staged" "1" "status: M_ → staged=1"
assert_eq "$_arc_unstaged" "0" "status: M_ → unstaged=0"

# 8b. Unstaged only: " M file"
_test_status " M file.txt"
assert_eq "$_arc_staged" "0" "status: _M → staged=0"
assert_eq "$_arc_unstaged" "1" "status: _M → unstaged=1"

# 8c. Untracked: "?? file"
_test_status "?? file.txt"
assert_eq "$_arc_untracked" "1" "status: ?? → untracked=1"

# 8d. Conflict UU
_test_status "UU file.txt"
assert_eq "$_arc_conflicts" "1" "status: UU → conflicts=1"

# 8e. Conflict AA
_test_status "AA file.txt"
assert_eq "$_arc_conflicts" "1" "status: AA → conflicts=1"

# 8f. Both staged+unstaged: "MM file"
_test_status "MM file.txt"
assert_eq "$_arc_staged" "1" "status: MM → staged=1"
assert_eq "$_arc_unstaged" "1" "status: MM → unstaged=1"

# 8g. Mixed output
_test_status "M  a.txt
 M b.txt
?? c.txt
UU d.txt"
assert_eq "$_arc_staged" "1" "status: mixed → staged=1"
assert_eq "$_arc_unstaged" "1" "status: mixed → unstaged=1"
assert_eq "$_arc_untracked" "1" "status: mixed → untracked=1"
assert_eq "$_arc_conflicts" "1" "status: mixed → conflicts=1"

# 8h. Empty output
_test_status ""
assert_eq "$_arc_staged" "0" "status: empty → staged=0"
assert_eq "$_arc_unstaged" "0" "status: empty → unstaged=0"
assert_eq "$_arc_untracked" "0" "status: empty → untracked=0"
assert_eq "$_arc_conflicts" "0" "status: empty → conflicts=0"

# --------------------------------------------------------------------------
# 9. _arc_clear_cache_hook
# --------------------------------------------------------------------------

# Populate cache so we can detect clearing
_fill_cache() {
  _arc_status_cache="dirty"
  _arc_status_cache_time=9999999999
}

# 9a. arc rebase → clears
_fill_cache
_arc_clear_cache_hook "arc rebase"
assert_eq "$_arc_status_cache" "" "clear_cache_hook: arc rebase clears"

# 9b. arst → clears
_fill_cache
_arc_clear_cache_hook "arst"
assert_eq "$_arc_status_cache" "" "clear_cache_hook: arst clears"

# 9c. vim → does NOT clear
_fill_cache
_arc_clear_cache_hook "vim somefile"
assert_eq "$_arc_status_cache" "dirty" "clear_cache_hook: vim does not clear"

# --------------------------------------------------------------------------
# 10. _arc_inject_prompt
# --------------------------------------------------------------------------

# Re-define _arc_inject_prompt since the sourced version unregisters itself
source "$PLUGIN_DIR/arc.plugin.zsh"
function arc_repo_root() { echo "$FAKE_ROOT"; }

# 10a. Injects prompt_arc after prompt_git
function build_prompt() { prompt_git; }
_arc_inject_prompt
assert_eq "$(functions build_prompt | grep -c prompt_arc)" "1" \
  "_arc_inject_prompt injects prompt_arc"

# 10b. Doesn't double-inject — re-source to get _arc_inject_prompt back
source "$PLUGIN_DIR/arc.plugin.zsh"
function arc_repo_root() { echo "$FAKE_ROOT"; }
_arc_inject_prompt
assert_eq "$(functions build_prompt | grep -c prompt_arc)" "1" \
  "_arc_inject_prompt no double inject"

# 10c. Does nothing if build_prompt doesn't exist
unfunction build_prompt 2>/dev/null
source "$PLUGIN_DIR/arc.plugin.zsh"
function arc_repo_root() { echo "$FAKE_ROOT"; }
_arc_inject_prompt 2>/dev/null
# Should not create build_prompt
(( $+functions[build_prompt] )); local bp_exists=$?
assert_rc $bp_exists 1 "_arc_inject_prompt noop without build_prompt"

# --------------------------------------------------------------------------
# Summary
# --------------------------------------------------------------------------

echo ""
total=$((pass + fail))
if (( fail == 0 )); then
  echo "PASS: $pass/$total"
  exit 0
else
  echo "FAILED: $fail/$total tests failed"
  exit 1
fi
