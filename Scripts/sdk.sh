# Sourced by build.sh and package.sh.
# From the macOS 27 SDK on, SwiftUI's @State is a macro whose compiler plug-in ships with Xcode but
# not with the Command Line Tools. Without it, build against the newest macOS 26 SDK, which the
# Command Line Tools also install.
if [ -z "${SDKROOT:-}" ]; then
  _dev=$(xcode-select -p)
  if [ "$_dev" = /Library/Developer/CommandLineTools ] &&
     ! ls "$_dev"/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib >/dev/null 2>&1; then
    _sdk=$(ls -d "$_dev"/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1 || true)
    if [ -n "$_sdk" ]; then export SDKROOT="$_sdk"; echo "→ Using $(basename "$_sdk")"; fi
  fi
fi
