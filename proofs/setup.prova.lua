-- Proofs for scripts/golang-setup.sh and the steps in action.yml that run it.
--
-- Each proof runs one phase of the script in a scratch repository with fake `go`, `protoc` and
-- `sudo` first on PATH. The fakes record every command they're given, one argument per field, so
-- a proof reads back exactly what the action asked for and in what order. Nothing is installed.
--
-- SETUP_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- broken version).

local SCRIPT = os.getenv("SETUP_SCRIPT") or (prova.root .. "/scripts/golang-setup.sh")
local D = "docs/design/setup.md#"

-- One fake, installed under each tool's name. Each call appends one line to $FAKE_LOG: the tool's
-- name, then its arguments, joined by the unit separator (\31), so an argument with spaces stays
-- one field.
--   FAKE_GO_VERSION  what `go version` reports (default "go version go1.23.5 linux/amd64")
--   FAKE_FAIL        "tool arg1" of a command that fails, e.g. "go install" or "sudo apt-get"
local FAKE = [=[#!/usr/bin/env bash
name="$(basename "$0")"
( IFS=$'\037'; printf '%s\n' "$name${*:+$'\037'}$*" ) >> "$FAKE_LOG"
if [ -n "${FAKE_FAIL:-}" ] && [ "$FAKE_FAIL" = "$name ${1:-}" ]; then
  echo "fake $name: failing as asked" >&2
  exit 1
fi
case "$name ${1:-}" in
  "go version") echo "${FAKE_GO_VERSION:-go version go1.23.5 linux/amd64}" ;;
  "protoc --version") echo "libprotoc 3.21.12" ;;
esac
exit 0
]=]

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

local function joined(list) return table.concat(list, " ") end

-- A scratch repository with the fakes on PATH.
local function world(t)
  local root = t:tempdir("world")
  local w = { root = root, repo = root .. "/repo", bin = root .. "/bin", log = root .. "/tools.log" }
  fs.mkdir(w.repo)
  fs.mkdir(w.bin)
  for _, tool in ipairs({ "go", "protoc", "sudo" }) do
    fs.write(w.bin .. "/" .. tool, FAKE)
    shell.run({ "chmod", "+x", w.bin .. "/" .. tool }, { check = true })
  end
  fs.write(w.log, "")

  -- Run one phase in the repository. env: INPUT_* and FAKE_* overrides.
  function w.run(phase, env)
    local output = root .. "/github_output"
    fs.write(output, "")
    local e = {
      PATH = w.bin .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      GITHUB_OUTPUT = output,
      FAKE_LOG = w.log,
    }
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ "bash", SCRIPT, phase }, { cwd = w.repo, env = e, merge_stderr = true, timeout = "30s" })
    local out = {}
    for _, l in ipairs(lines(fs.read(output))) do
      local k, v = l:match("^([%w_%-]+)=(.*)$")
      if k then out[k] = v end
    end
    return { code = r.code, log = r.stdout, out = out, raw = fs.read(output) }
  end

  -- Every tool command so far, each joined with spaces ("sudo apt-get update").
  function w.calls()
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do out[#out + 1] = joined(split(l, "\31")) end
    return out
  end

  return w
end

local function opts(covers)
  return { requires = { "bash" }, covers = covers }
end

local function action() return fs.read(prova.root .. "/action.yml") end

-- The text of the step whose run line invokes `phase` (from its `- name:` to the run line).
local function block(text, phase)
  local s = text:find('scripts/golang%-setup%.sh" ' .. phase:gsub("%-", "%%-"))
  assert(s, "no step runs phase " .. phase)
  local start = 1
  for i in text:gmatch("()    %- name:") do
    if i < s then start = i end
  end
  return text:sub(start, s)
end

-- The default of one input, as action.yml declares it.
local function default(text, input)
  local s = text:find("\n  " .. input:gsub("%-", "%%-") .. ":\n")
  assert(s, "no input " .. input)
  return text:sub(s):match('\n    default: "([^"]*)"')
end

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml runs setup-go, then each phase, in order, under its condition", opts({ D .. "steps-wired" }), function(t)
  local a = action()
  local setup_go = a:find("uses: actions/setup%-go@v6")
  t:expect(setup_go, "setup-go is the first step"):never():is_nil()
  local order = {}
  for phase in a:gmatch('scripts/golang%-setup%.sh" ([%a%-]+)') do order[#order + 1] = phase end
  t:expect(joined(order)):equals("version protoc-needed protoc-install download")
  t:expect(a:find('scripts/golang%-setup%.sh" version') > setup_go, "the version is read after setup-go"):is_true()

  for run in a:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end

  t:expect(block(a, "protoc-install")):contains("if: steps.protoc-needed.outputs.needed == 'true'")
  t:expect(block(a, "download")):contains("if: inputs.install-dependencies == 'true'")
  for _, phase in ipairs({ "version", "protoc-needed" }) do
    t:expect(block(a, phase), phase .. " runs unconditionally"):never():contains("if:")
  end
  for _, phase in ipairs({ "protoc-needed", "download" }) do
    t:expect(block(a, phase), phase .. " runs in the working directory")
      :contains("working-directory: ${{ inputs.working-directory }}")
  end
  for _, phase in ipairs({ "version", "protoc-install" }) do
    t:expect(block(a, phase), phase .. " runs at the workspace root"):never():contains("working-directory:")
  end
  t:expect(block(a, "version")):contains("id: go-version")
  t:expect(block(a, "protoc-needed")):contains("id: protoc-needed")
  t:expect(block(a, "protoc-needed")):contains("INPUT_INSTALL_PROTOC: ${{ inputs.install-protoc }}")
  t:expect(block(a, "protoc-install")):contains("INPUT_PROTOC_GEN_GO_VERSION: ${{ inputs.protoc-gen-go-version }}")
  t:expect(block(a, "protoc-install")):contains("INPUT_PROTOC_GEN_GO_GRPC_VERSION: ${{ inputs.protoc-gen-go-grpc-version }}")

  t:expect(a):contains("value: ${{ steps.go-version.outputs.version }}")
  t:expect(a):contains("value: ${{ steps.setup-go.outputs.cache-hit }}")
  t:expect(a):contains("value: ${{ steps.protoc-needed.outputs.needed }}")
end)

prova.test("setup-go takes the version from go.mod in the working directory unless go-version is set", opts({ D .. "go-version-source" }), function(t)
  local a = action()
  t:expect(a):contains("id: setup-go\n      uses: actions/setup-go@v6")
  t:expect(a):contains("go-version: ${{ inputs.go-version }}\n")
  t:expect(a):contains("go-version-file: ${{ inputs.go-version == '' && format('{0}/{1}', inputs.working-directory, inputs.go-version-file) || '' }}")
  t:expect(a):contains("cache: ${{ inputs.cache == 'true' }}")
  t:expect(a):contains("cache-dependency-path: ${{ inputs.cache-dependency-path }}")
  t:expect(default(a, "go-version")):equals("")
  t:expect(default(a, "go-version-file")):equals("go.mod")
  t:expect(default(a, "cache")):equals("true")
  t:expect(a):contains("  cache-dependency-path:\n" ..
    "    description: \"Dependency file the cache key is computed from. go.sum is generated rather than rendered, so a fresh clone may not have one yet — go.mod is the stable fallback.\"\n" ..
    "    required: false\n    default: |\n      go.sum\n      go.mod\n")
end)

prova.test("the defaults: protoc on demand, pinned plugin versions, no module download", opts({ D .. "defaults" }), function(t)
  local a = action()
  t:expect(default(a, "install-protoc")):equals("auto")
  t:expect(default(a, "protoc-gen-go-version")):equals("v1.36.5")
  t:expect(default(a, "protoc-gen-go-grpc-version")):equals("v1.5.1")
  t:expect(default(a, "install-dependencies")):equals("false")
  t:expect(default(a, "working-directory")):equals(".")

  -- Run without inputs, the script falls back to the same values.
  local w = world(t)
  t:expect(w.run("protoc-needed", {}).out.needed, "no proto/: auto is false"):equals("false")
  fs.mkdir(w.repo .. "/proto")
  t:expect(w.run("protoc-needed", {}).out.needed, "proto/: auto is true"):equals("true")
  w.run("protoc-install", {})
  local calls = w.calls()
  t:expect(calls[3]):equals("go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.5")
  t:expect(calls[4]):equals("go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.5.1")
end)

-- ── the Go version ───────────────────────────────────────────────────────────────────────────

prova.test("go-version is what `go version` reports, without the go prefix", opts({ D .. "version-output" }), function(t)
  local w = world(t)
  local r = w.run("version", { FAKE_GO_VERSION = "go version go1.24.2 darwin/arm64" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.out.version):equals("1.24.2")
  t:expect(r.log):contains("Go version: 1.24.2")
  t:expect(w.calls()[1]):equals("go version")
end)

-- ── whether protoc is needed ─────────────────────────────────────────────────────────────────

prova.test("auto installs protoc only when a proto/ directory exists", opts({ D .. "protoc-auto" }), function(t)
  local w = world(t)
  t:expect(w.run("protoc-needed", { INPUT_INSTALL_PROTOC = "auto" }).out.needed):equals("false")
  fs.write(w.repo .. "/proto", "a file named proto is not the directory\n")
  t:expect(w.run("protoc-needed", { INPUT_INSTALL_PROTOC = "auto" }).out.needed):equals("false")
  shell.run({ "rm", w.repo .. "/proto" }, { check = true })
  fs.mkdir(w.repo .. "/proto")
  local r = w.run("protoc-needed", { INPUT_INSTALL_PROTOC = "auto" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.out.needed):equals("true")
  t:expect(r.log):contains("protobuf toolchain needed: true")
  t:expect(#w.calls(), "deciding runs no tool"):equals(0)
end)

prova.test("true and false force the protobuf toolchain on or off", opts({ D .. "protoc-explicit" }), function(t)
  local w = world(t)
  t:expect(w.run("protoc-needed", { INPUT_INSTALL_PROTOC = "true" }).out.needed, "true without proto/"):equals("true")
  fs.mkdir(w.repo .. "/proto")
  t:expect(w.run("protoc-needed", { INPUT_INSTALL_PROTOC = "false" }).out.needed, "false with proto/"):equals("false")
end)

prova.test("any other install-protoc fails the step and decides nothing", opts({ D .. "protoc-invalid" }), function(t)
  local w = world(t)
  for _, value in ipairs({ "yes", "TRUE", "" }) do
    local r = w.run("protoc-needed", { INPUT_INSTALL_PROTOC = value })
    t:expect(r.code, value):equals(1)
    t:expect(r.log, value):contains("::error title=Invalid install-protoc::Expected 'auto', 'true' or 'false', got '" .. value .. "'.")
    t:expect(r.raw, value .. " wrote an output"):equals("")
  end
end)

prova.test("an install-protoc carrying $(...) is reported, never run", opts({ D .. "inputs-are-data" }), function(t)
  local w = world(t)
  local marker = w.root .. "/pwned"
  local value = "auto\"; touch " .. marker .. "; echo \"$(touch " .. marker .. ")"
  local r = w.run("protoc-needed", { INPUT_INSTALL_PROTOC = value })
  t:expect(r.code):equals(1)
  t:expect(fs.exists(marker), "the input ran as shell code"):is_false()
  t:expect(r.log):contains("got '" .. value .. "'")
end)

-- ── installing protoc ────────────────────────────────────────────────────────────────────────

prova.test("installing the protobuf toolchain: apt protoc, then both Go plugins, then a version check", opts({ D .. "protoc-install" }), function(t)
  local w = world(t)
  local r = w.run("protoc-install", {
    INPUT_PROTOC_GEN_GO_VERSION = "v1.30.0",
    INPUT_PROTOC_GEN_GO_GRPC_VERSION = "v1.3.0",
  })
  t:expect(r.code, r.log):equals(0)
  t:expect(table.concat(w.calls(), "\n")):equals(table.concat({
    "sudo apt-get update",
    "sudo apt-get install -y protobuf-compiler",
    "go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.30.0",
    "go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.3.0",
    "protoc --version",
  }, "\n"))
  t:expect(r.log):contains("::group::Installing protobuf toolchain")
  t:expect(r.log):contains("::endgroup::")
end)

prova.test("a failed install fails the step without running what follows", opts({ D .. "protoc-install" }), function(t)
  local w = world(t)
  local r = w.run("protoc-install", { FAKE_FAIL = "go install" })
  t:expect(r.code):never():equals(0)
  t:expect(table.concat(w.calls(), "\n")):equals(table.concat({
    "sudo apt-get update",
    "sudo apt-get install -y protobuf-compiler",
    "go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.5",
  }, "\n"))
end)

-- ── downloading modules ──────────────────────────────────────────────────────────────────────

prova.test("install-dependencies runs go mod download", opts({ D .. "download" }), function(t)
  local w = world(t)
  local r = w.run("download", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(table.concat(w.calls(), "\n")):equals("go mod download")
  t:expect(r.log):contains("::group::Downloading Dependencies")
  local f = world(t).run("download", { FAKE_FAIL = "go mod" })
  t:expect(f.code, "a failed download fails the step"):never():equals(0)
end)
