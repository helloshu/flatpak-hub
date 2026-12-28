#!/usr/bin/env bash
# Build extra-data Flatpak shells into a GPG-signed OSTree archive-z2 repository.
set -euo pipefail

REPO_DIR="${1:?usage: $0 <ostree-repo-dir>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ -z "${FLATPAK_GPG_PRIVATE_KEY:-}" ]; then
  echo "ERROR: FLATPAK_GPG_PRIVATE_KEY environment variable is required" >&2
  exit 1
fi

WORK_TMP="$(mktemp -d)"
GNUPGHOME="${WORK_TMP}/gnupg"
mkdir -p "${GNUPGHOME}" "${REPO_DIR}"
chmod 700 "${GNUPGHOME}"
trap 'rm -rf "${WORK_TMP}"' EXIT
export GNUPGHOME

printf '%s\n' "${FLATPAK_GPG_PRIVATE_KEY}" | gpg --batch --import >/dev/null 2>&1
FPR="$(gpg --batch --list-secret-keys --with-colons | awk -F: '/^fpr:/{print $10; exit}')"
if [ -z "${FPR}" ]; then
  echo "ERROR: Failed to extract GPG fingerprint from imported secret key" >&2
  exit 1
fi
if [ -f "${ROOT}/config/gpg-public-key.b64" ]; then
  PUB_GNUPG="${WORK_TMP}/gnupg-pub"
  mkdir -p "${PUB_GNUPG}"
  chmod 700 "${PUB_GNUPG}"
  base64 --decode < "${ROOT}/config/gpg-public-key.b64" | GNUPGHOME="${PUB_GNUPG}" gpg --batch --import >/dev/null 2>&1
  EXPECTED_FPR="$(GNUPGHOME="${PUB_GNUPG}" gpg --batch --list-keys --with-colons | awk -F: '/^fpr:/{print $10; exit}')"
  if [ -n "${EXPECTED_FPR}" ] && [ "${FPR}" != "${EXPECTED_FPR}" ]; then
    echo "ERROR: Imported GPG private key fingerprint (${FPR}) != committed public key (${EXPECTED_FPR})" >&2
    exit 1
  fi
fi
echo "[ostree] Signing with GPG fingerprint: ${FPR}"

verify_cached_ostree() {
  ostree --repo="${REPO_DIR}" fsck --quiet || return 1
  local ref show_out
  while IFS= read -r ref; do
    [ -n "${ref}" ] || continue
    case "${ref}" in
      app/*|runtime/*)
        show_out="$(ostree --repo="${REPO_DIR}" show --gpg-homedir="${GNUPGHOME}" "${ref}" 2>&1)" || return 1
        if printf '%s\n' "${show_out}" | grep -qiE "BAD signature|Can't check signature|No signatures found"; then
          return 1
        fi
        if ! printf '%s\n' "${show_out}" | grep -Fq 'Good signature from'; then
          return 1
        fi
        ;;
    esac
  done < <(ostree --repo="${REPO_DIR}" refs)
  return 0
}

if [ -f "${REPO_DIR}/config" ]; then
  if verify_cached_ostree; then
    echo "[ostree] Verified cached OSTree repository integrity and GPG signatures"
  else
    echo "::warning::[ostree] Cached OSTree repository failed fsck or GPG signature verification; rebuilding cleanly from scratch"
    rm -rf "${REPO_DIR}"
    mkdir -p "${REPO_DIR}"
  fi
fi

if [ ! -f "${REPO_DIR}/config" ]; then
  ostree --repo="${REPO_DIR}" init --mode=archive-z2
fi

flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

declare -A ACTIVE_APPS=()
for app_json in "${ROOT}"/registry/*/app.json; do
  app_dir="$(dirname "${app_json}")"
  app_id="$(basename "${app_dir}")"
  ACTIVE_APPS["${app_id}"]=1
  manifest="${app_dir}/${app_id}.yml"
  echo "::group::Building extra-data wrapper for ${app_id}"
  (
    cd "${app_dir}"
    flatpak-builder \
      --force-clean \
      --disable-rofiles-fuse \
      --user \
      --install-deps-from=flathub \
      --repo="${REPO_DIR}" \
      --default-branch=stable \
      --state-dir="${WORK_TMP}/state" \
      --gpg-sign="${FPR}" \
      --gpg-homedir="${GNUPGHOME}" \
      "${WORK_TMP}/build-${app_id}" \
      "${manifest}"
  )
  echo "::endgroup::"
done

while IFS= read -r ref; do
  [ -n "${ref}" ] || continue
  case "${ref}" in
    app/*|runtime/*)
      ref_kind="${ref%%/*}"
      ref_rest="${ref#*/}"
      ref_id="${ref_rest%%/*}"
      keep=0
      if [ -n "${ACTIVE_APPS[${ref_id}]+x}" ]; then
        keep=1
      elif [ "${ref_kind}" = "runtime" ]; then
        for active_id in "${!ACTIVE_APPS[@]}"; do
          case "${ref_id}" in
            "${active_id}".*)
              keep=1
              break
              ;;
          esac
        done
      fi
      if [ "${keep}" -eq 0 ]; then
        echo "[ostree] Pruning removed ref: ${ref}"
        ostree --repo="${REPO_DIR}" refs --delete "${ref}"
      fi
      ;;
  esac
done < <(ostree --repo="${REPO_DIR}" refs)

flatpak build-update-repo \
  --title="Flatpak Hub (helloshu)" \
  --generate-static-deltas \
  --prune \
  --gpg-sign="${FPR}" \
  --gpg-homedir="${GNUPGHOME}" \
  "${REPO_DIR}"

if [ ! -s "${REPO_DIR}/summary" ] || [ ! -s "${REPO_DIR}/summary.sig" ]; then
  echo "ERROR: OSTree summary or summary.sig missing in ${REPO_DIR}" >&2
  exit 1
fi
echo "[ostree] Signed OSTree repository ready at ${REPO_DIR}"
