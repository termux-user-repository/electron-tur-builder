#!/usr/bin/env bash
set -euo pipefail

cd "$(realpath "$(dirname "$0")")/../.."

GITHUB_EVENT_NAME="${1:-}"
TARGET_ARCH="${2:-}"
WORKFLOW_PATH="${3:-}"

[[ "${GITHUB_EVENT_NAME}" == "push" ]] || exit 1
[[ -n "${OLD_COMMIT:-}" && -n "${HEAD_COMMIT:-}" && -n "${GITHUB_TOKEN:-}" && -n "${GITHUB_REPOSITORY:-}" && -n "${TARGET_ARCH}" && -n "${WORKFLOW_PATH}" ]] || exit 1
[[ "$(git branch --show-current)" == "main" ]] || exit 1

commit_count="$(git rev-list --count --no-merges "${OLD_COMMIT}..${HEAD_COMMIT}" 2>/dev/null || echo 0)"
[[ "${commit_count}" -eq 1 ]] || exit 1

pkg_dir="$(
	git diff-tree --no-commit-id --name-only -r "${OLD_COMMIT}" "${HEAD_COMMIT}" \
		| awk -F/ '{print (NF >= 2 ? $1"/"$2 : $0)}' \
		| sort -u
)"
expected_asset_glob=""
case "${pkg_dir}" in
	tur-electron/electron-43-host-tools)
		if [[ "${TARGET_ARCH}" != "i686" ]]; then
			expected_asset_glob="electron-43-host-tools-*-${TARGET_ARCH}.tar.zst"
		fi
		;;
	tur-electron/electron-43)
		case "${TARGET_ARCH}" in
			aarch64) expected_asset_glob="electron-v*-linux-arm64.zip" ;;
			x86_64) expected_asset_glob="electron-v*-linux-x64.zip" ;;
			arm) expected_asset_glob="electron-v*-linux-armv7l.zip" ;;
			i686) expected_asset_glob="" ;;
			*) exit 1 ;;
		esac
		;;
	*)
		exit 1
		;;
esac

if ! run_id="$(GH_TOKEN="${GITHUB_TOKEN}" .github/scripts/verify_autoupdate_run.sh "${HEAD_COMMIT}" "${WORKFLOW_PATH}")"; then
	exit 1
fi

artifact_url="$(
	curl -fsSL \
		-H "Authorization: token ${GITHUB_TOKEN}" \
		-H "Accept: application/vnd.github+json" \
		"https://api.github.com/repos/${GITHUB_REPOSITORY}/actions/runs/${run_id}/artifacts" \
		| jq -r --arg prefix "debs-${TARGET_ARCH}-" \
			'[.artifacts[]? | select(.expired == false and (.name | startswith($prefix)))] | sort_by(.created_at) | last | .archive_download_url // empty'
)"
if [[ -z "${artifact_url}" ]]; then
	echo "No matching artifact debs-${TARGET_ARCH}* found in run ${run_id}." >&2
	exit 1
fi

echo "Reusing autoupdate build artifacts from https://github.com/${GITHUB_REPOSITORY}/actions/runs/${run_id}"
artifact_zip="${HOME}/.termux-build/_cache/artifact-${run_id}.zip"
mkdir -p "$(dirname "${artifact_zip}")" output artifacts
rm -f "${artifact_zip}"

curl \
	--fail \
	--show-error \
	--location \
	-H "Authorization: token ${GITHUB_TOKEN}" \
	"${artifact_url}" \
	--output "${artifact_zip}"

unzip -p "${artifact_zip}" '*.tar' \
	| tar xvf - --wildcards --strip-components=1 -C output 'debs/*' --exclude='*.txt' --exclude='.placeholder'
if [[ -n "${expected_asset_glob}" ]]; then
	unzip -o "${artifact_zip}" "${expected_asset_glob}" -d artifacts
	if ! compgen -G "artifacts/${expected_asset_glob}" >/dev/null; then
		echo "Expected release asset '${expected_asset_glob}' not found in artifact from run ${run_id}." >&2
		exit 1
	fi
fi

echo "skip-building=true" >> "${GITHUB_OUTPUT:-/dev/null}"
echo "::notice::Reusing autoupdate branch build artifacts from workflow run ${run_id}; building is skipped."
