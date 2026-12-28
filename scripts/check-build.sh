# Sourced by scripts/check-*.sh from the repository root: compile a check against
# Sources, then run it where it cannot see this Mac's settings, files or accounts.

# compile_check <Check.swift> <out-binary> [swiftc-flag...]   (default flag: -O)
# Compiles Sources (minus the app's entry point) + the check once per content hash
# and reuses the binary while nothing changed: repeat runs skip the ~1-2 min swiftc step.
compile_check() {
  local check="$1" out="$2"
  shift 2
  if [ $# -eq 0 ]; then set -- -O; fi
  local cache_dir="${DASH_CHECK_CACHE:-$HOME/Library/Caches/dash-island-checks}"
  local sources
  sources=$(find Sources -name '*.swift' ! -path 'Sources/App/*' | sort)
  local key
  # shellcheck disable=SC2086
  key=$( { swiftc --version 2>&1; echo "$*"; cat $sources "$check"; } | shasum -a 256 | cut -c1-20)
  mkdir -p "$cache_dir"
  find "$cache_dir" -type f -mtime +7 -delete 2>/dev/null || true
  if [ ! -x "$cache_dir/$key" ]; then
    echo "→ compiling check ($key)" >&2
    # shellcheck disable=SC2086
    swiftc "$@" -j 6 -parse-as-library -target arm64-apple-macos13.0 \
      -framework SwiftUI -framework AppKit -framework Combine -framework Security \
      -framework ServiceManagement -framework CoreGraphics \
      $sources "$check" -o "$cache_dir/$key.tmp"
    mv "$cache_dir/$key.tmp" "$cache_dir/$key"
  else
    echo "→ reusing compiled check ($key)" >&2
  fi
  cp "$cache_dir/$key" "$out"
}

# stage_check <folder>: what a check looks for beside its binary, and an empty home.
stage_check() {
  mkdir "$1/home"
  cp -R Sources/Resources/{VendorLogos,*.lproj} "$1/"
}

# run_check <folder> [NAME=value...] <command> [argument...]
# Runs in the folder with that home and nothing else from this environment.
run_check() {
  local dir="$1"
  shift
  (cd "$dir" && env -i HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" PATH=/usr/bin:/bin "$@")
}
