#!/bin/sh
set -eu
cd "$(dirname "$0")"
echo '2f88ec81588050dc85c4527cce3d0e6f376b1f8a5aefa0ebae2c1167b45e8c98  release.pub' | sha256sum -c -
openssl dgst -sha256 -verify release.pub -signature SHA256SUMS.sig SHA256SUMS
for arch in amd64 arm64; do
  sum=$(awk -v p="./linux-$arch/relay" '$2==p {print $1}' SHA256SUMS)
  printf '%s  relay-%s\n' "$sum" "$arch" | sha256sum -c -
done
