#!/usr/bin/env bash
#
# Builds CCMenu from a clean export of HEAD, signs it with a Developer ID
# certificate, notarizes and staples it, then checks it the way Gatekeeper
# checks a downloaded app. With --publish, also creates a GitHub release on
# the `origin` repository with the notarized zip.
#
# Usage:
#   scripts/release.sh <tag>                          # build, notarize, verify
#   scripts/release.sh <tag> --publish <notes-file>   # ... and publish
#
# Example: scripts/release.sh v28.0d3-fork.3 --publish notes.md
#
# Requirements:
#   - a "Developer ID Application" certificate of $TEAM_ID in the keychain
#   - a notarytool keychain profile, created once per machine with
#     `xcrun notarytool store-credentials <profile> --key … --key-id … --issuer …`
#   - `gh` authenticated, for --publish only
#
# Environment overrides: TEAM_ID, NOTARY_PROFILE.

set -euo pipefail

TEAM_ID="${TEAM_ID:-B46RRKF26J}"
NOTARY_PROFILE="${NOTARY_PROFILE:-immosquare-notary}"
SCHEME="CCMenu"
APP_NAME="CCMenu.app"

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

usage() {
  sed -n '8,12p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
}

TAG="${1:-}"
[[ -n "${TAG}" && "${TAG}" != -* ]] || usage
shift
PUBLISH=false
NOTES_FILE=""
if [[ "${1:-}" == "--publish" ]]; then
  PUBLISH=true
  NOTES_FILE="${2:-}"
  [[ -f "${NOTES_FILE}" ]] || die "--publish needs an existing notes file"
  NOTES_FILE="$(cd "$(dirname "${NOTES_FILE}")" && pwd)/$(basename "${NOTES_FILE}")"
elif [[ -n "${1:-}" ]]; then
  usage
fi

ROOT="$(git rev-parse --show-toplevel)"
cd "${ROOT}"
COMMIT="$(git rev-parse HEAD)"
VERSION="${TAG#v}"
[[ -n "${VERSION}" ]] || usage
OUT="${ROOT}/build/release/${VERSION}"
SRC="${OUT}/src"
APP="${OUT}/DerivedData/Build/Products/Release/${APP_NAME}"
ZIP="${OUT}/CCMenu-${VERSION}.zip"

step "Preflight"
git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null && die "tag ${TAG} already exists locally"
IDENTITIES="$(security find-identity -v -p codesigning)"
grep -q "Developer ID Application: .*(${TEAM_ID})" <<<"${IDENTITIES}" \
  || die "no 'Developer ID Application' certificate for team ${TEAM_ID} in the keychain"
if ${PUBLISH}; then
  REPO="$(git remote get-url origin | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##')"
  git fetch -q origin
  REMOTE_BRANCHES="$(git branch -r --contains "${COMMIT}")"
  grep -q "origin/" <<<"${REMOTE_BRANCHES}" \
    || die "HEAD ${COMMIT:0:7} is not pushed to origin; the release would point to a commit nobody can see"
  gh release view "${TAG}" -R "${REPO}" >/dev/null 2>&1 && die "release ${TAG} already exists on ${REPO}"
fi
echo "tag ${TAG}, commit ${COMMIT:0:7}, team ${TEAM_ID}, profile ${NOTARY_PROFILE}"

# Building from `git archive` guarantees the zip matches the tagged commit,
# whatever is modified or untracked in the working tree.
step "Exporting HEAD"
rm -rf "${OUT}"
mkdir -p "${SRC}"
git archive "${COMMIT}" | tar -x -C "${SRC}"

# Signing settings are passed on the command line so the project file does
# not need to carry a team. `--timestamp` and the disabled entitlement
# injection are both required by notarization: without them the build
# succeeds and only the notarization fails.
step "Building ${SCHEME} (Release, Developer ID)"
(
  cd "${SRC}"
  xcodebuild -project CCMenu.xcodeproj -scheme "${SCHEME}" -configuration Release \
    -derivedDataPath "${OUT}/DerivedData" \
    DEVELOPMENT_TEAM="${TEAM_ID}" \
    CODE_SIGN_STYLE=Manual \
    "CODE_SIGN_IDENTITY=Developer ID Application" \
    OTHER_CODE_SIGN_FLAGS=--timestamp \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    build >"${OUT}/xcodebuild.log" 2>&1
) || { tail -30 "${OUT}/xcodebuild.log"; die "build failed, full log in ${OUT}/xcodebuild.log"; }

step "Checking signature"
codesign --verify --deep --strict "${APP}"
SIGN_INFO="$(codesign -dvv "${APP}" 2>&1)"
grep -q "^Authority=Developer ID Application: .*(${TEAM_ID})" <<<"${SIGN_INFO}" || die "app is not signed with Developer ID ${TEAM_ID}"
grep -q "^Timestamp=" <<<"${SIGN_INFO}" || die "signature has no secure timestamp"
ENTITLEMENTS="$(codesign -d --entitlements - --xml "${APP}" 2>/dev/null)"
grep -q "get-task-allow" <<<"${ENTITLEMENTS}" \
  && die "app carries the get-task-allow entitlement, notarization would reject it"
echo "Developer ID ${TEAM_ID}, timestamped, no get-task-allow"

step "Notarizing (usually a few minutes)"
ditto -c -k --keepParent "${APP}" "${OUT}/notarize.zip"
xcrun notarytool submit "${OUT}/notarize.zip" --keychain-profile "${NOTARY_PROFILE}" \
  --wait --output-format json >"${OUT}/notarize.json" || true
[[ -s "${OUT}/notarize.json" ]] || die "notarytool returned nothing, check the profile ${NOTARY_PROFILE}"
SUBMISSION_ID="$(plutil -extract id raw "${OUT}/notarize.json")"
STATUS="$(plutil -extract status raw "${OUT}/notarize.json")"
if [[ "${STATUS}" != "Accepted" ]]; then
  xcrun notarytool log "${SUBMISSION_ID}" --keychain-profile "${NOTARY_PROFILE}" || true
  die "notarization status: ${STATUS} (submission ${SUBMISSION_ID})"
fi
echo "accepted (submission ${SUBMISSION_ID})"

step "Stapling"
xcrun stapler staple -q "${APP}"
xcrun stapler validate -q "${APP}"

# The app built here is never quarantined, so Gatekeeper would not look at
# it. A quarantined copy reproduces what a colleague gets after a download.
step "Checking with Gatekeeper as a downloaded app"
CHECK="${OUT}/gatekeeper-check"
mkdir -p "${CHECK}"
ditto "${APP}" "${CHECK}/${APP_NAME}"
xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");Safari;" "${CHECK}/${APP_NAME}"
spctl -a -vv -t exec "${CHECK}/${APP_NAME}" 2>&1 | tee "${OUT}/spctl.log"
grep -q "source=Notarized Developer ID" "${OUT}/spctl.log" || die "Gatekeeper does not accept the app as notarized"
rm -rf "${CHECK}"

# The distributed zip is made after stapling: the one sent to Apple has no ticket.
step "Packaging"
ditto -c -k --keepParent "${APP}" "${ZIP}"
echo "${ZIP}"

if ${PUBLISH}; then
  step "Publishing ${TAG} on ${REPO}"
  gh release create "${TAG}" "${ZIP}" -R "${REPO}" --target "${COMMIT}" \
    --title "CCMenu ${VERSION}" --notes-file "${NOTES_FILE}" --latest
  git fetch -q origin --tags
else
  printf '\nNot published. To publish, rerun with: --publish <notes-file>\n'
fi
