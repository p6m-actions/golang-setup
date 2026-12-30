# Setup

This document specifies what `golang-setup` does with its inputs: what it asks `actions/setup-go`
for, the commands it runs, and how it computes its outputs. The logic is
`scripts/golang-setup.sh`, one phase per bash step of `action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/setup.prova.lua`. The proofs run the script with fake `go`, `protoc` and `sudo` on `PATH`
that record every command, so nothing is installed.

One step is delegated and not proven here: `actions/setup-go` installs the toolchain and runs the
cache. These proofs pin down what the action asks it for, and the commands the action runs itself.

## The steps

<!-- claim: steps-wired -->
`action.yml` runs `actions/setup-go` first, then the phases in this order: version, protoc-needed,
then protoc-install when protoc-needed decided `true`, and download when `install-dependencies` is
`true`. protoc-needed and download run in `working-directory`; version and protoc-install run at
the workspace root. Each bash step hands its inputs to the script through `INPUT_*` environment
variables and interpolates none into its `run` line. The outputs are `go-version` from the version
phase, `cache-hit` from `actions/setup-go`, and `protoc-installed` from protoc-needed.

<!-- claim: go-version-source -->
When `go-version` is empty, `actions/setup-go` reads the version from `go-version-file` inside
`working-directory` (default `go.mod`), so a module states its Go version once. When `go-version`
is set, it wins and no file is read. Caching is on when `cache` is `true` (the default), keyed on
`cache-dependency-path`, which defaults to `go.sum` with `go.mod` as the fallback for a fresh clone
that has no `go.sum` yet.

<!-- claim: defaults -->
Without inputs, `install-protoc` is `auto`, `protoc-gen-go-version` is `v1.36.5`,
`protoc-gen-go-grpc-version` is `v1.5.1`, `install-dependencies` is `false`, and
`working-directory` is `.`.

## Inputs are data

<!-- claim: inputs-are-data -->
Every input reaches the script as an environment variable. An input that contains quotes or
`$(...)` is passed through unchanged and is never run as shell code.

Before this rule, the inputs were interpolated into the step's bash, so an `install-protoc` value
containing `$(...)` ran a command on the runner. Every value the action accepts behaves as before.

## The Go version

<!-- claim: version-output -->
The `go-version` output is the version `go version` reports, without its `go` prefix, such as
`1.23.5`.

## The protobuf toolchain

<!-- claim: protoc-auto -->
When `install-protoc` is `auto`, the protobuf toolchain is installed only when `working-directory`
holds a `proto/` directory. A file named `proto` doesn't count.

<!-- claim: protoc-explicit -->
`install-protoc: true` installs the toolchain whether or not `proto/` exists, and
`install-protoc: false` never installs it.

<!-- claim: protoc-invalid -->
Any other `install-protoc` value fails the step with
`::error title=Invalid install-protoc::Expected 'auto', 'true' or 'false', got 'VALUE'.` and sets
no output.

<!-- claim: protoc-install -->
Installing the toolchain runs, in order: `sudo apt-get update`,
`sudo apt-get install -y protobuf-compiler`,
`go install google.golang.org/protobuf/cmd/protoc-gen-go@PROTOC_GEN_GO_VERSION`,
`go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@PROTOC_GEN_GO_GRPC_VERSION`, and
`protoc --version`. A command that fails stops the step there and fails it.

## Modules

<!-- claim: download -->
When `install-dependencies` is `true`, the action runs `go mod download` in `working-directory`. A
failed download fails the step.
