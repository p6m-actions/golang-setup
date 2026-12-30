#!/usr/bin/env bash
# The logic of p6m-actions/golang-setup, one phase per invocation:
#
#   golang-setup.sh version | protoc-needed | protoc-install | download
#
# action.yml runs each phase as its own step, after actions/setup-go has installed the toolchain.
# Inputs arrive as INPUT_* environment variables, never interpolated into the script, so an input
# containing a quote or `$(...)` is data, not code:
#
#   INPUT_INSTALL_PROTOC              auto | true | false (default "auto")
#   INPUT_PROTOC_GEN_GO_VERSION       protoc-gen-go version to install (default "v1.36.5")
#   INPUT_PROTOC_GEN_GO_GRPC_VERSION  protoc-gen-go-grpc version to install (default "v1.5.1")
#
# Outputs go to $GITHUB_OUTPUT. The specification is docs/design/setup.md.
set -euo pipefail

output="${GITHUB_OUTPUT:-/dev/null}"
phase="${1:-}"

case "$phase" in
  version)
    VERSION=$(go version | cut -d' ' -f3 | sed 's/^go//')
    echo "version=$VERSION" >> "$output"
    echo "Go version: $VERSION"
    ;;

  protoc-needed)
    install_protoc="${INPUT_INSTALL_PROTOC-auto}"
    case "$install_protoc" in
      true)  NEEDED=true ;;
      false) NEEDED=false ;;
      auto)
        # A gRPC service carries proto/ and imports bindings generated from it. Anything else
        # has no use for protoc, and installing it would just slow every build down.
        if [ -d proto ]; then NEEDED=true; else NEEDED=false; fi
        ;;
      *)
        echo "::error title=Invalid install-protoc::Expected 'auto', 'true' or 'false', got '${install_protoc}'."
        exit 1
        ;;
    esac
    echo "needed=$NEEDED" >> "$output"
    echo "protobuf toolchain needed: $NEEDED"
    ;;

  protoc-install)
    echo "::group::Installing protobuf toolchain"
    # protoc itself is a standalone binary the runner does not ship; the two plugins are Go
    # tools, installed into GOPATH/bin, which setup-go has already put on PATH.
    sudo apt-get update
    sudo apt-get install -y protobuf-compiler
    go install "google.golang.org/protobuf/cmd/protoc-gen-go@${INPUT_PROTOC_GEN_GO_VERSION-v1.36.5}"
    go install "google.golang.org/grpc/cmd/protoc-gen-go-grpc@${INPUT_PROTOC_GEN_GO_GRPC_VERSION-v1.5.1}"
    protoc --version
    echo "::endgroup::"
    ;;

  download)
    echo "::group::Downloading Dependencies"
    go mod download
    echo "::endgroup::"
    ;;

  *)
    echo "usage: golang-setup.sh version|protoc-needed|protoc-install|download" >&2
    exit 2
    ;;
esac
