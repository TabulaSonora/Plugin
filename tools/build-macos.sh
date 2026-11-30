#!/bin/zsh
# Builds, tests, signs and notarises the macOS release from a clean checkout, in one command.
#
# Usage: tools/build-macos.sh [--adhoc] [--no-notarise] [--profile NAME]
#
#   --adhoc         sign ad hoc (no certificate). Runs on this Mac; Gatekeeper rejects it elsewhere.
#   --no-notarise   sign with the Developer ID but skip Apple's notary service.
#   --profile NAME  the notarytool keychain profile (default TabulaSonora).
#
# This is the front half that tools/release.sh leaves out: it configures and builds the universal
# preset, runs the tests, checks that the signing identity and notary credentials exist, and then
# hands over to release.sh, which signs, notarises, staples and packs the DMG. The checks come
# first so a missing certificate is reported in seconds rather than after a twenty-minute build.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="TabulaSonora"
ADHOC=0
NOTARISE=1

while (( $# )); do
    case "$1" in
        --adhoc)       ADHOC=1; NOTARISE=0 ;;
        --no-notarise) NOTARISE=0 ;;
        --profile)     PROFILE="$2"; shift ;;
        -h|--help)     sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)             echo "Unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

die() { print -u2 -- "$1"; exit 1; }

# ---- Tools ------------------------------------------------------------------------------------

for tool in cmake ninja xcrun codesign; do
    command -v "$tool" >/dev/null || die "$tool is not on PATH. cmake and ninja come from Homebrew (brew install cmake ninja); the rest from the Xcode command-line tools (xcode-select --install)."
done

# ---- Signing identity -------------------------------------------------------------------------

if [[ "$ADHOC" == 1 ]]; then
    IDENTITY="-"
else
    IDENTITY="${TSPLUG_SIGN_IDENTITY:-}"
    if [[ -z "$IDENTITY" ]]; then
        # An "Apple Development" certificate signs fine but only for this team's own devices;
        # Gatekeeper and the notary service both refuse it, so only a Developer ID will do here.
        IDENTITY="$(security find-identity -v -p codesigning \
                    | sed -nE 's/^ *[0-9]+\) [0-9A-F]{40} "(Developer ID Application: .*)"$/\1/p' \
                    | head -1)"
    fi
    if [[ -z "$IDENTITY" ]]; then
        die "No \"Developer ID Application\" certificate in the keychain.

To get one (needs a paid Apple Developer Program membership; only the team's Account Holder
can create Developer ID certificates):

  1. Xcode > Settings > Accounts, select your Apple ID and team, click Manage Certificates...
  2. Click + and choose Developer ID Application. Xcode creates the key and installs the
     certificate in your login keychain.
  3. Check: security find-identity -v -p codesigning   (it should list \"Developer ID Application\")

Then run this script again. To build without a certificate meanwhile:
  tools/build-macos.sh --adhoc"
    fi
fi
echo "== signing as: $IDENTITY"

# ---- Notary credentials -----------------------------------------------------------------------

if [[ "$NOTARISE" == 1 && -z "${TSPLUG_NOTARY_KEY:-}" ]]; then
    # `history` is the cheapest call that proves the stored credentials work against Apple.
    if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
        die "No working notarytool keychain profile named \"$PROFILE\".

Create it once (the password never reaches this script):

  1. At https://account.apple.com, Sign-In and Security > App-Specific Passwords, make one.
  2. Find your Team ID at https://developer.apple.com/account under Membership details.
  3. xcrun notarytool store-credentials $PROFILE \\
         --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID --password APP_SPECIFIC_PASSWORD

Or sign without notarising: tools/build-macos.sh --no-notarise"
    fi
fi

# ---- Build and test ---------------------------------------------------------------------------

cd "$ROOT"
echo "== submodules"
git submodule update --init --recursive

echo "== configure"
# The copy step would install an unsigned universal build over whatever debug build is in
# ~/Library/Audio/Plug-Ins; the release reaches users through the DMG, so it stays off, as in CI.
cmake --preset universal -DTSPLUG_COPY_AFTER_BUILD=OFF

echo "== build"
cmake --build --preset universal

echo "== test"
ctest --preset universal

# ---- Sign, notarise, pack ---------------------------------------------------------------------

export TSPLUG_SIGN_IDENTITY="$IDENTITY"
if [[ "$NOTARISE" == 0 ]]; then
    export TSPLUG_SKIP_NOTARISE=1
fi
exec "$ROOT/tools/release.sh" "$PROFILE"
