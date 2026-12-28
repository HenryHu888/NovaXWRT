#!/usr/bin/env bash
# Only invoked after both verified build outputs have been signed.
set -euo pipefail
tag=${XWRT_RELEASE_TAG:?}
[[ "$tag" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]{2}-r[1-9][0-9]{0,5}$ ]]
[[ "$GITHUB_REF" == refs/heads/main && "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]]
out="$RUNNER_TEMP/release"
test -s "$out/ota.json.sig"
jq -e --arg tag "$tag" --arg rev "$GITHUB_SHA" \
  '.tag == $tag and .revision == $rev and (.images | keys) == ["mt3600be","x86_64"]' "$out/ota.json" >/dev/null

prefix="XWRT-${GITHUB_SHA:0:12}"
git archive --format=tar.gz --prefix="$prefix/" --output="$out/$prefix-source.tar.gz" "$GITHUB_SHA"
for target in mt3600be x86_64; do
	dir="$RUNNER_TEMP/outputs/$target"
	cp "$dir"/*.manifest "$out/"
	tar -czf "$out/$prefix-$target-buildinfo.tar.gz" -C "$dir" \
		--exclude='*.bin' --exclude='*.img.gz' --exclude='*.qcow2' .
done
cp "$RUNNER_TEMP"/outputs/mt3600be/*-{initramfs-kernel,squashfs-sysupgrade}.bin "$out/"
cp "$RUNNER_TEMP"/outputs/x86_64/*-combined-efi.{img.gz,qcow2} "$out/"
(cd "$out" && sha256sum -- * > SHA256SUMS)

# A retry can resume its own draft. Never overwrite a published release or reuse another tag.
api="repos/$GITHUB_REPOSITORY/releases"
release=$(gh api --paginate "$api?per_page=100" | jq -c --arg tag "$tag" '.[] | select(.tag_name == $tag)')
if [[ -n "$release" ]]; then
	jq -e --arg rev "$GITHUB_SHA" '.target_commitish == $rev' <<< "$release" >/dev/null
	if [[ $(jq .draft <<< "$release") == false ]]; then
		echo "Already published $tag"
		exit 0
	fi
	id=$(jq -r .id <<< "$release")
else
	refs=$(git ls-remote --tags origin "refs/tags/$tag")
	test -z "$refs"
	id=$(gh api "$api" -f tag_name="$tag" -f target_commitish="$GITHUB_SHA" -f name="XWRT $tag" \
		-F body=@"$RUNNER_TEMP/notes" -F draft=true --jq .id)
fi
gh release upload "$tag" "$out"/* --clobber
gh api "$api/$id" | jq -r '.assets[] | select(.state == "uploaded") |
	"\(.digest | ltrimstr("sha256:"))  \(.name)"' | sort > "$RUNNER_TEMP/uploaded"
(cd "$out" && sha256sum -- * | sort) | diff -u - "$RUNNER_TEMP/uploaded"

# A slower earlier build may finish after a newer push.
latest=$(gh release list --exclude-drafts --exclude-pre-releases --json tagName,isLatest \
	--jq '.[] | select(.isLatest) | .tagName')
promote=true
if [[ -n "$latest" ]] && ! printf '%s\n' "$latest" "$tag" | sort -V -C; then promote=false; fi
gh api -X PATCH "$api/$id" -F draft=false -f make_latest="$promote" --jq .html_url
