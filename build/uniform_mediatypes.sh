#!/bin/bash
# Give every layer of a local image the same (OCI) media type, so that
# Apptainer and skopeo can pull it straight from a registry.
#
#   build/uniform_mediatypes.sh IMAGE[:TAG]
#
# build.sh (coawst and romspath) runs this after every `docker build`; run it
# by hand on an older local image before pushing it again.
#
# Why: with Docker's containerd image store and the classic builder (Docker
# without the buildx plugin), `docker build` writes an OCI manifest in which the
# base image's layers (Ubuntu from Docker Hub, which is OCI) keep their OCI
# media type but the layers the build adds are labelled Docker
# (application/vnd.docker.image.rootfs.diff.tar.gzip). `docker push` uploads
# that manifest as it is. Docker accepts the mix; `apptainer build
# x.sif docker://...` fails with "blob is not correct mediatype", and so does
# skopeo.
#
# Fix: containerd's own converter (`ctr images convert --oci`) relabels the
# Docker layers as OCI. The layers are the same gzip bytes with the same
# digests, so no data is copied: only a new manifest (a few kB) is written. The
# image's digest changes; its contents and layout don't.
#
# Nothing is done (and nothing needs doing) with the classic image store, which
# pushes Docker manifests with Docker layers throughout, or with images that are
# already uniform (e.g. built by buildx/BuildKit with OCI media types).
#
# Needs access to containerd's socket: root, or sudo (asked for if needed).
set -euo pipefail
[ $# -eq 1 ] || { echo "usage: $0 IMAGE[:TAG]" >&2; exit 2; }
img=$1

if ! docker info -f '{{range .DriverStatus}}{{.}} {{end}}' 2>/dev/null \
        | grep -q 'io.containerd.snapshotter'; then
    echo "uniform_mediatypes: classic image store, layer types already uniform"
    exit 0
fi

# Full reference as containerd stores it: docker.io/library/coawst:x for coawst:x
ref=$img
case "$ref" in *@*) echo "uniform_mediatypes: give a tag, not a digest" >&2; exit 2 ;; esac
first=${ref%%/*}
if [ "$first" = "$ref" ]; then
    ref=docker.io/library/$ref
elif ! [[ "$first" == *.* || "$first" == *:* || "$first" == localhost ]]; then
    ref=docker.io/$ref
fi
last=${ref##*/}
[[ "$last" == *:* ]] || ref=$ref:latest

if ctr -n moby version > /dev/null 2>&1; then ctr=(ctr -n moby); else ctr=(sudo ctr -n moby); fi

# Layer media types of the image (each manifest, if it is an index)
types() {
    local d
    d=$("${ctr[@]}" images ls "name==$1" | awk -v r="$1" '$1 == r {print $3}')
    [ -n "$d" ] || { echo "uniform_mediatypes: no local image $1" >&2; return 1; }
    "${ctr[@]}" content get "$d" | python3 -I -c '
import json, subprocess, sys
ctr = sys.argv[1:]
def layers(m):
    if "manifests" in m:          # an index: look into each manifest present locally
        for d in m["manifests"]:
            r = subprocess.run(ctr + ["content", "get", d["digest"]], capture_output=True)
            if r.returncode == 0:
                yield from layers(json.loads(r.stdout))
    else:
        for l in m.get("layers", []):
            yield l["mediaType"]
print(" ".join(sorted(set(layers(json.load(sys.stdin))))))
' "${ctr[@]}"
}

before=$(types "$ref")
if [[ "$before" != *vnd.docker.image.rootfs* ]]; then
    echo "uniform_mediatypes: $img already uniform ($before)"
    exit 0
fi
tmp=$ref-uniform-tmp
"${ctr[@]}" images rm "$tmp" > /dev/null 2>&1 || true
"${ctr[@]}" images convert --oci "$ref" "$tmp" > /dev/null
"${ctr[@]}" images tag --force "$tmp" "$ref" > /dev/null
"${ctr[@]}" images rm "$tmp" > /dev/null
after=$(types "$ref")
if [ "$after" != application/vnd.oci.image.layer.v1.tar+gzip ]; then
    echo "uniform_mediatypes: $img still has layer types: $after" >&2
    exit 1
fi
echo "uniform_mediatypes: $img layers now all $after"
