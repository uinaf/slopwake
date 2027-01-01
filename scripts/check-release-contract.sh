#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${repo_root}"

for script in scripts/*.sh; do bash -n "$script"; done
[[ -x scripts/install.sh ]] || {
  echo "error: scripts/install.sh must be executable" >&2
  exit 1
}
install_help="$(scripts/install.sh --help)"
grep -Fq -- '--version VERSION' <<<"${install_help}"
grep -Fq -- '--install-dir DIRECTORY' <<<"${install_help}"
grep -Fq -- '--force' <<<"${install_help}"
grep -Fq 'https://raw.githubusercontent.com/uinaf/slopwake/main/scripts/install.sh' README.md
grep -Fq '| bash -s -- --help' README.md
head -n 1 README.md | grep -Eq '^!\[[^]]*\]\(https://uinaf\.dev/[^)]+\)$' || {
  echo "error: README.md banner must be hosted on https://uinaf.dev/" >&2
  exit 1
}
if grep -En '^[[:space:]]*(@[[:alnum:]_]+[[:space:]]+)*((public|internal|package|fileprivate|private)[[:space:]]+)?import[[:space:]]+' Sources/SlopwakeCore/*.swift | grep -Ev '^[^:]+:[0-9]+:[[:space:]]*import[[:space:]]+(Foundation|Darwin)[[:space:]]*$'; then
  echo "error: Sources/SlopwakeCore/*.swift may only import Foundation or Darwin" >&2
  exit 1
fi
awk '
  index($0, "chmod -R u+rwX,go+rX,go-w \"$staged_app\"") { normalized = NR }
  index($0, "codesign --verify --deep --strict --verbose=2 \"$staged_app\"") { signed = NR }
  index($0, "spctl --assess --type execute --verbose=2 \"$staged_app\"") { assessed = NR }
  index($0, "mv \"$staged_app\" \"$target_app\"") { replaced = NR }
  END {
    if (normalized > 0 && signed > normalized && assessed > signed && replaced > assessed) exit 0
    print "installer must normalize, revalidate, and replace the staged app in order" > "/dev/stderr"
    exit 1
  }
' scripts/install.sh
ruby -rjson -e 'JSON.parse(File.read("renovate.json"))'
ruby -ryaml -rstrscan -rjson - <<'RUBY'
def evaluate(source, context)
  scanner = StringScanner.new(source)
  tokens = []
  until (scanner.skip(/\s*/) && scanner.eos?)
    token = scanner.scan(/cancelled\(\)|==|!=|&&|\|\||[!()]|'(?:[^']|'')*'|[A-Za-z_][\w.-]*/)
    abort "unsupported expression: #{source}" unless token
    tokens << token
  end
  value = either(tokens, context, source)
  abort "unsupported expression: #{source}" unless tokens.empty?
  value
end

def truthy?(value)
  ![nil, false, "", 0].include?(value)
end

def either(tokens, context, source)
  value = both(tokens, context, source)
  while tokens.first == "||"
    tokens.shift
    right = both(tokens, context, source)
    value = right unless truthy?(value)
  end
  value
end

def both(tokens, context, source)
  value = equality(tokens, context, source)
  while tokens.first == "&&"
    tokens.shift
    right = equality(tokens, context, source)
    value = right if truthy?(value)
  end
  value
end

def equality(tokens, context, source)
  value = operand(tokens, context, source)
  while ["==", "!="].include?(tokens.first)
    operator = tokens.shift
    right = operand(tokens, context, source)
    same = value.is_a?(String) && right.is_a?(String) ? value.casecmp?(right) : value == right
    value = operator == "==" ? same : !same
  end
  value
end

def operand(tokens, context, source)
  token = tokens.shift
  case token
  when "!" then !truthy?(operand(tokens, context, source))
  when "("
    value = either(tokens, context, source)
    abort "unsupported expression: #{source}" unless tokens.shift == ")"
    value
  when "true" then true
  when "false" then false
  when /\A'/ then token[1...-1].gsub("''", "'")
  else context.fetch(token) { abort "unsupported context #{token} in: #{source}" }
  end
end

def resolve(value, context)
  return value unless value.is_a?(String)
  whole = value.match(/\A\s*\$\{\{(.*)\}\}\s*\z/m)
  return evaluate(whole[1], context) if whole && !whole[1].include?("}}")
  value.gsub(/\$\{\{(.*?)\}\}/m) { evaluate(Regexp.last_match(1), context).to_s }
end

def condition(value, context)
  return true if value.nil?
  value = value.to_s
  truthy?(value.include?("${{") ? resolve(value, context) : evaluate(value, context))
end

def github(event, run_id, extra = {})
  {
    "github.workflow" => "CI",
    "github.repository" => "uinaf/slopwake",
    "github.event_name" => event,
    "github.ref" => event == "pull_request" ? "refs/pull/7/merge" : "refs/heads/main",
    "github.run_id" => run_id,
  }.merge(extra)
end

def concurrency(job, context)
  settings = job["concurrency"]
  settings = { "group" => settings } if settings.is_a?(String)
  abort "job is missing a concurrency group" unless settings.is_a?(Hash) && settings["group"]
  [resolve(settings["group"], context).to_s, truthy?(resolve(settings.fetch("cancel-in-progress", false), context))]
end

workflow = YAML.load_file(".github/workflows/release.yml")
triggers = workflow.key?("on") ? workflow["on"] : workflow[true]
abort "preserve required CI verification" unless workflow["name"] == "CI" && triggers.key?("pull_request") && triggers.dig("push", "branches") == ["main"]
abort "dispatch must only rehearse" unless triggers.fetch("workflow_dispatch").nil?
jobs = workflow.fetch("jobs")
abort "verify must gate every lane" unless jobs.dig("verify", "needs") == %w[changes verify-contract verify-product]

product = jobs.fetch("verify-product")
pull_requests = %w[1 2].map { |id| concurrency(product, github("pull_request", id)) }
unless pull_requests.map(&:first).uniq.size == 1 && pull_requests.all?(&:last)
  abort "verify-product must cancel superseded runs of the same pull request"
end
%w[push workflow_dispatch].each do |event|
  runs = %w[3 4].map { |id| concurrency(product, github(event, id)) }
  if runs[0][0] == runs[1][0] || runs.any?(&:last)
    abort "verify-product must give every #{event} run its own group and never cancel it"
  end
end
product_steps = product.fetch("steps")
abort "verify-product must fingerprint the Xcode toolchain" unless product_steps.any? { |step| step["id"] == "xcode-toolchain" }
caches = product_steps.select { |step| step["uses"].to_s.start_with?("actions/cache@") }
cache_paths = lambda do |prefix|
  step = caches.find { |cache| cache.dig("with", "key").to_s.start_with?(prefix) }
  abort "verify-product must restore a #{prefix} cache" unless step
  step.dig("with", "path").to_s.split("\n").map(&:strip)
end
cache_paths.call("verify-swiftpm-v1-")
xcode_paths = cache_paths.call("verify-xcode-v1-")
missing = [".artifacts/xcodegen", "Slopwake.xcodeproj", "DerivedData/Test", "DerivedData/Build"] - xcode_paths
abort "the Xcode cache must keep #{missing.join(', ')}" unless missing.empty?

release_runs = [%w[push 5], %w[push 6], %w[workflow_dispatch 7]].map { |event, id| concurrency(workflow, github(event, id)) }
unless release_runs.map(&:first).uniq.size == 1 && release_runs.none?(&:last) && workflow.dig("concurrency", "queue") == "max"
  abort "release must queue every run in one non-cancelling group"
end
abort "PR verification must not queue behind itself" unless %w[1 2].map { |id| concurrency(workflow, github("pull_request", id)).first }.uniq.size == 2

calls = {"plan"=>"plan-track", "sign"=>"sign-app", "publish"=>"publish-track", "inspect"=>"inspect-release", "cask"=>"update-cask"}
calls.each do |name, target|
  ref = jobs.fetch(name).fetch("uses")
  abort "pin #{target} by SHA" unless ref.match?(%r{\Auinaf/\.github/\.github/workflows/#{target}\.yml@[a-f0-9]{40}\z})
end
abort "deny permissions by default" unless workflow["permissions"] == {}
signing_keys = %w[APPLE_DEVELOPER_ID_CERTIFICATE_P12_BASE64 APPLE_DEVELOPER_ID_CERTIFICATE_PASSWORD APPLE_NOTARY_API_KEY_P8_BASE64]
jobs.each do |name, job|
  keys = name == "sign" ? signing_keys : []
  abort "unexpected release secrets for #{name}" unless job.fetch("secrets", {}) == keys.to_h { |key| [key, "${{ secrets.#{key} }}"] }
  other = job.reject { |key, _| key == "secrets" }
  abort "keep credentials out of #{name}" if job.key?("environment") || other.to_s.match?(/\bsecrets\s*[.\[]/i)
  abort "#{name} must propagate failures" if job["continue-on-error"]
  writes = job.fetch("permissions").select { |_, access| access == "write" }.keys.sort
  expected = {"publish"=>["contents"], "attest"=>%w[attestations id-token], "cask"=>["id-token"]}
  abort "unexpected write access in #{name}" unless writes == expected.fetch(name, [])
end
abort "cask needs OIDC and read access to the inspected release and signed artifact" unless jobs.dig("cask", "permissions") == {"id-token"=>"write", "actions"=>"read", "contents"=>"read", "attestations"=>"read"}

chain = {
  "plan"=>%w[verify], "build"=>%w[verify plan], "sign"=>%w[plan build],
  "trial"=>%w[plan sign], "attest"=>%w[plan sign trial], "publish"=>%w[plan sign attest],
  "inspect"=>%w[plan publish], "cask"=>%w[plan sign inspect]
}
chain.each do |name, dependencies|
  abort "wrong dependencies for #{name}" unless Array(jobs.dig(name, "needs")).sort == dependencies.sort
end
context = github("push", "8", {
  "cancelled()"=>false, "needs.verify.result"=>"success", "needs.plan.result"=>"success",
  "needs.plan.outputs.version"=>"1.2.3", "needs.plan.outputs.notes-id"=>"101",
  "needs.plan.outputs.binding"=>"sha256:" + "a" * 64,
  "needs.build.outputs.artifact-id"=>"102", "needs.sign.outputs.artifact-id"=>"103",
  "needs.build.outputs.sha256"=>"b" * 64,
  "needs.sign.result"=>"success", "needs.trial.result"=>"success", "needs.publish.outputs.state"=>"complete"
})
enabled = lambda { |name, changes| condition(jobs.fetch(name)["if"], context.merge(changes)) }
chain.each_key { |name| abort "#{name} must run for a release" unless enabled.call(name, {}) }
%w[plan sign attest publish].each do |name|
  [github("workflow_dispatch","9"), github("pull_request","10"), {"github.ref"=>"refs/heads/topic"}].each do |event|
    abort "#{name} must only run on pushes to main" if enabled.call(name, event)
  end
end
manual = github("workflow_dispatch", "9", {"needs.plan.result"=>"skipped", "needs.plan.outputs.version"=>""})
abort "dispatch must rehearse packaging after verification" unless enabled.call("build", manual) && !enabled.call("build", manual.merge("needs.verify.result"=>"failure"))
abort "empty plan must stop before packaging" if enabled.call("build", {"needs.plan.outputs.version"=>""})
abort "failed verification must block packaging" if enabled.call("build", {"needs.verify.result"=>"failure"})
abort "cancelled workflow must stop" if enabled.call("build", {"cancelled()"=>true})
abort "missing signed artifact" if enabled.call("attest", {"needs.sign.outputs.artifact-id"=>""})
%w[failure skipped cancelled].each do |result|
  abort "trial requires successful signing" if enabled.call("trial", {"needs.sign.result"=>result})
  abort "only attest tested bytes" if enabled.call("attest", {"needs.trial.result"=>result})
end
["", "draft", "superseded"].each do |state|
  abort "inspect only complete releases" if enabled.call("inspect", {"needs.publish.outputs.state"=>state})
end
abort "cask must require successful inspection" if jobs.fetch("cask").key?("if")

archive = "slopwake-1.2.3-macos-universal.zip"
manifest = {"tag"=>"v1.2.3", "checksums"=>"SHA256SUMS", "archives"=>archive}
inputs = {
  "sign"=>{"version"=>"1.2.3", "artifact-id"=>"102", "sha256"=>"b" * 64, "team"=>"54QY62678F",
           "profile"=>{"app"=>"slopwake", "executable"=>"slopwake", "identifier"=>"dev.uinaf.slopwake",
                       "architectures"=>%w[arm64 x86_64], "resources"=>%w[PkgInfo Resources/AppIcon.icns Resources/Assets.car],
                       "archive"=>"slopwake-{version}-macos-universal.zip"}},
  "publish"=>{"artifact-id"=>"103", "notes-id"=>"101", "binding"=>"sha256:" + "a" * 64},
  "inspect"=>manifest.merge("require-bloodletter"=>true),
  "cask"=>{"version"=>"1.2.3", "artifact-id"=>"103", "notes-id"=>"101", "binding"=>"sha256:" + "a" * 64}
}
inputs.each do |name, expected|
  actual = jobs.fetch(name).fetch("with").transform_values { |value| resolve(value, context) }
  actual["profile"] = JSON.parse(actual.fetch("profile")) if name == "sign"
  abort "#{name} must use the planned version and same-run artifacts" unless actual == expected
end
expected_xcode = File.read(".xcode-version").strip
abort "invalid .xcode-version" unless expected_xcode.match?(/\A\d+\.\d+\z/)
read_xcode = %q{echo "version=$(tr -d '[:space:]' < .xcode-version)" >> "$GITHUB_OUTPUT"}
%w[verify-product build trial].each do |name|
  job = jobs.fetch(name)
  steps = job.fetch("steps")
  abort "honor CI_RUNNER_MACOS in #{name}" unless resolve(job["runs-on"], {"vars.CI_RUNNER_MACOS"=>"custom"}) == "custom" && resolve(job["runs-on"], {"vars.CI_RUNNER_MACOS"=>""}) == "zci-macos"
  abort "read .xcode-version in #{name}" unless steps.any? { |step| step["id"] == "xcode" && step["run"] == read_xcode }
  select = steps.find { |step| step["uses"].to_s.start_with?("maxim-lobanov/setup-xcode@") }
  abort "select Xcode from .xcode-version in #{name}" unless select && select.dig("with", "xcode-version") == '${{ steps.xcode.outputs.version }}'
end
build = jobs.fetch("build")
abort "expose the ZIP digest" unless build.dig("outputs", "sha256") == '${{ steps.digest.outputs.sha256 }}'
abort "expose the unsigned upload ID" unless build.dig("outputs", "artifact-id") == '${{ steps.upload.outputs.artifact-id }}'
upload = build.fetch("steps").find { |step| step["id"] == "upload" }
abort "upload only unsigned.zip" unless upload.dig("with", "path") == "unsigned.zip" && upload["uses"].start_with?("actions/upload-artifact@")
commands = build.fetch("steps").map { |step| step["run"] }.compact
unless commands == [read_xcode,
                    'make build RELEASE_VERSION="$VERSION" BUILD_NUMBER="$GITHUB_RUN_NUMBER"',
                    'ditto -c -k --keepParent DerivedData/Build/Build/Products/Release/slopwake.app unsigned.zip',
                    %q{echo "sha256=$(shasum -a 256 unsigned.zip | cut -d ' ' -f 1)" >> "$GITHUB_OUTPUT"}]
  abort "package the versioned unsigned release build"
end
version = build.fetch("steps").find { |step| step["run"] == commands[1] }.dig("env","VERSION")
abort "stamp the planned version" unless resolve(version, context) == "1.2.3" && resolve(version, manual) == "0.0.1"
%w[trial attest].each do |name|
  steps = jobs.fetch(name).fetch("steps")
  abort "require every #{name} step" if steps.any? { |step| step["if"] || step["continue-on-error"] }
  download = steps.find { |step| step["uses"].to_s.start_with?("actions/download-artifact@") }
  abort "#{name} must download by signed ID" unless resolve(download.dig("with", "artifact-ids"), context) == "103" && download.dig("with","path") == "dist"
end
trial = jobs.dig("trial", "steps")
abort "verify the signed checksum before smoke" unless trial.any? { |step| step["run"] == "shasum -a 256 -c SHA256SUMS" && step["working-directory"] == "dist" }
extract = trial.find { |step| step["run"].to_s.start_with?("ditto -x") }
abort "smoke the signed ZIP" unless resolve(extract.dig("env", "ARCHIVE"), context) == archive && trial.last["run"] == "scripts/smoke-installed-app.sh trial/slopwake.app"
attest = jobs.dig("attest", "steps")
unless attest.size == 2 && attest.last["uses"].start_with?("actions/attest@") && resolve(attest.last.dig("with", "subject-path"), context) == "dist/#{archive}"
  abort "attest only the signed universal ZIP"
end
RUBY
grep -Fq -- '--use-cache' scripts/generate-project.sh
grep -Fq -- '--cache-path "${cache_path}"' scripts/generate-project.sh
for package_flag in -disableAutomaticPackageResolution -skipPackageUpdates; do
  grep -Fq -- "${package_flag}" Makefile
done
grep -Fq '"${app}/Contents/MacOS/slopwake" &' scripts/smoke-installed-app.sh

project_version="$(sed -n 's/^        MARKETING_VERSION: //p' project.yml)"
[[ "${project_version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "error: project.yml must provide a stable local build version" >&2
  exit 1
}
grep -Fq 'CODE_SIGNING_ALLOWED=NO' Makefile
grep -Fq 'MARKETING_VERSION=$(RELEASE_VERSION)' Makefile
grep -Fq 'CURRENT_PROJECT_VERSION=$(BUILD_NUMBER)' Makefile

echo "release contract ok"
