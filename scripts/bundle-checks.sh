# Sourced by the scripts that inspect a built app.

# macOS ships bash 3.2, where a failed [[ ]] does not trip set -e. Always add || fail.
fail() { echo "error: $*" >&2; exit 1; }

# expect_plist <app> <key> <value>
expect_plist() {
  local value
  value="$(plutil -extract "$2" raw "$1/Contents/Info.plist")" || fail "no $2 in $1"
  [[ "$value" == "$3" ]] || fail "unexpected $2 in $1: $value"
}

# expect_arm64 <executable>
expect_arm64() {
  [[ -x "$1" && "$(lipo -archs "$1")" == arm64 ]] || fail "not an arm64 executable: $1"
}
