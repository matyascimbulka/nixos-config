# Configuration tests

## Full builds

`builds/default.nix` registers actual output derivations under `checks`, discovered
from `nixosConfigurations`, their MicroVM definitions, and `homeConfigurations`.
Checks are registered on the derivation's build platform. Current targets are:

- `build-host-jupiter`
- `build-guest-jupiter-<vm>` for `access`, `ai`, `dns`, `identity`, `ingress`, `matrix` and
  `monitoring`
- `build-home-matyas-server`

Run all build targets independently of the evaluation suites:

```sh
nix build --no-link --keep-going .#checks.x86_64-linux.build-all
```

Or build one output:

```sh
nix build --no-link .#checks.x86_64-linux.build-guest-jupiter-matrix
```

`build-all` is a link farm referencing every registered build output. Building it
requires those outputs to be realized, either built locally or obtained from a
binary cache. Unlike evaluation-check success markers, these checks cover the
actual system and Home Manager artifacts. A cached result is a successful
realization; it does not mean the output was rebuilt locally.

`nix flake check` includes these builds. `nix flake check --no-build` only evaluates
them. Evaluation failures can stop the full command before builds run; targeted
build commands are useful when diagnosing a separate evaluation failure.

Builds do not activate Home Manager, switch the host, install a bootloader, start
VMs, decrypt production secrets, or contact application APIs. They may download
dependencies. Runtime-pulled Docker images are not fetched or tested by these
system builds. VM boot, networking, credential delivery, and application behavior
remain separate runtime checks.

## Deployment tests

`deployment/default.nix` discovers deployment suite modules and registers
`deployment-<suite>` checks on Jupiter's target platform. `deployment/jupiter.nix`
evaluates the actual host, all configured guests, and standalone Home Manager.
Guest evaluation tests are discovered from Jupiter's VM definitions and exposed as
the `guests` group. Machine suites own the other deployment relationships:

- `jupiter.nix`: expected VM membership, matching guest/TAP identities, startup ordering,
  Tailscale membership, ephemeral debugging homes, and that updating one application VM or its
  address leaves every other VM's system unchanged.
- `disks.nix`: encryption, keys, unlocking and boot files of both disks, that no option lets
  Jupiter start with one disk by itself, the scrub, and VM images with checksums.
- `network.nix`: the address table, routed links, fixed DNS names, source checks, and every
  allowed connection. A new connection between VMs has to be added to its `policy`.
- `dns.nix`: Tailscale credentials, DNS/metrics exposure, resolver settings, and public versus
  internal DNS destinations.
- `ingress.nix`: Traefik, Tunnel and Tailscale credentials, exposure, which routes the internet can
  reach, and every route compared with the domain and published port of the VM that serves it.
- `identity.nix`: Pocket ID's credentials, storage, published ports and telemetry, and its groups,
  people and apps compared with the VMs that use them.
- `access.nix`: Teleport's storage and origin certificate, enrollment of every machine, and
  the resources it applies.
- `matrix.nix`: Element, Synapse, MAS and Hookshot, their shared private PostgreSQL and storage.
- `ai.nix`: the AI gateway's credentials, storage, published port and Teleport app.
- `monitoring.nix`: Grafana signing/OAuth credentials and OAuth endpoints, local data
  sources, remote scrape targets and exporter ports, log forwarding, and internal monitoring
  exposure.

`deployment/helpers.nix` supplies small assertion and configuration lookup helpers.
`extendHost` returns the same helpers for a changed host, and `withKey` for a host where one
machine has a Teleport key.
It is excluded from automatic module discovery. Credential checks explicitly name
the intended source, VM, service, and actual application references. The helper
checks host loading, VM forwarding, guest import, consumed paths, and host startup
dependencies. Grafana references are checked in their `$__file{...}` form. Template
checks inspect SOPS placeholders, not decrypted values.

Tests compare consumers with producer settings where practical. Independent policy
expectations pin the seven intended guests, Traefik's current LAN/Tailscale port
selection (including dashboard port 8080 for debugging), and the configured ingress
tailnet IP. That IP's actual ownership still requires a live check.

```sh
nix eval --json .#lib.deploymentTests
nix eval --json .#lib.deploymentTests.ingress
nix eval --json .#lib.deploymentTests.monitoring
nix build --no-link .#checks.x86_64-linux.deployment-{jupiter,guests,ingress}
```

These checks force the existing evaluation assertions and build only success
markers. They do not build or activate systems, read secret contents, or verify
runtime credential delivery. They also run with `nix flake check`.

To collect results even when individual assertions fail:

```sh
nix eval --json .#lib.deploymentTests --apply '
  suites: builtins.mapAttrs
    (_: tests: builtins.mapAttrs
      (_: result: (builtins.tryEval (builtins.deepSeq result true)).success)
      tests)
    suites
'
```

As with composition diagnostics, `false` is a failing test, not an expected-success
exception. Some evaluation errors are not caught by `tryEval`.

## Runtime tests

`runtime/jupiter-disks.nix` registers `runtime-jupiter-disks`. It installs Jupiter's real disk,
unlock and network modules on two virtual disks with a virtual TPM, and boots as a BIOS does. It proves:

- a start without a person or a network;
- unlocking over SSH;
- that the disks don't open without the TPM or with another one, only with the passphrase;
- that unlocking and SSH work with another network card, as after a mainboard swap;
- that one disk alone waits, and starts only after a `yes`;
- the repair of a disk that comes back;
- a disk replacement that is interrupted three times and by a restart, then a start from either disk;
- that `jupiter-disks check` notices faults, and that `erase-keys` works and reports a missing disk;
- that the installation shows the fingerprint of the SSH key for unlocking.

The Nix store comes from the test's host, so it doesn't cover nixos-anywhere or a full
installation.

`runtime/default.nix` registers `runtime-vm-network`, a NixOS VM test. It loads Jupiter's
evaluated firewall tables, routes and DNS settings into one test VM, with a network namespace in
place of each VM. It runs the packaged `check-vm-network` command there, then breaks the rules and
expects the command to notice. It also tries to claim a name over DHCP, stops a VM's link, and
checks access to and from the internet.
Docker, the services and the real MicroVMs aren't part of it.

```sh
nix build -L .#checks.x86_64-linux.runtime-{jupiter-disks,vm-network}
```

They need a Linux builder and are slow without KVM. An ARM Linux builder can emulate them with
`.extend { modules = [ ({ lib, ... }: { hostPkgs = lib.mkForce armPkgs; qemu.package = armPkgs.qemu; globalTimeout = 14400; }) ]; }`
and `kvm` in its `system-features`. On 2026-12-23 that worked in a Nix container in Docker Desktop
on the user's Mac.

`runtime/pocket-id.sh` runs the generated Pocket ID setup and Traefik configuration against the real
images in Docker. It checks the setup on empty, unchanged and hand-edited databases, that each app's
secret works, and which addresses the internet can reach. It isn't part of `nix flake check`, because
it needs Docker and downloads the images. It removes its containers when it ends.

```sh
tests/runtime/pocket-id.sh
```

## Composition tests

Run all composition assertions or one suite from the repository root:

```sh
nix eval --json .#lib.compositionTests
nix eval --json .#lib.compositionTests.alloy
```

Every suite is also registered as `composition-<suite>` under
`checks.x86_64-linux`, including `composition-docker`, `composition-grafana`,
`composition-microvm-platform`, and `composition-home-git`:

```sh
nix flake check --no-build
nix flake check
nix build --no-link .#checks.x86_64-linux.composition-docker
```

`--no-build` evaluates flake outputs and the composition assertions. The full
check command also builds registered checks. A composition check's build only
creates a success marker; it does not build the fixture systems. The system builds
registered above also run with the full command, as do the runtime tests.
The targeted `nix eval` commands evaluate only the requested test results.

Every named test should return `true`. A failed expectation stops evaluation with
its diagnostic. To inspect all cases despite an assertion failure:

```sh
nix eval --json .#lib.compositionTests --apply '
  suites: builtins.mapAttrs
    (_: tests: builtins.mapAttrs
      (_: value: (builtins.tryEval (builtins.deepSeq value true)).success)
      tests)
    suites
'
```

In that diagnostic output, `false` means the test failed; it is not a passing
negative test. `tryEval` catches assertion failures and thrown errors, but not
every evaluation error, so an unhandled error can still stop this command.

## Organization

The file layout mirrors the reusable source modules:

```text
composition/
  default.nix
  helpers.nix
  services/       # One suite per service; integrations follow their owner.
  containers/     # Traefik, Pocket ID, Teleport, PostgreSQL and the AI gateway.
  platforms/      # MicroVM networking, store sharing, and persistent SSH identity.
  profiles/       # Base, server and VM policy composition.
  users/          # Matyas account and embedded Home Manager.
  home/           # CLI groups, home profiles, and vcs/{git,jujutsu}.nix.
```

`composition/default.nix` is a flake-parts module. It discovers suite modules recursively using
import-tree, excluding itself and `helpers.nix`. It declares the mergeable result
option, supplies shared helpers, and creates one flake check per suite. Assertions
are forced before constructing check derivations, so `--no-build` checks them too.
The current fixtures and check wrappers target `x86_64-linux`.

Each suite is an outer flake-parts module that contributes results under
`flake.lib.compositionTests.<suite>`. Inside it, fixtures import real NixOS feature
modules into small NixOS configurations. The outer `config` is the flake-parts
configuration; a fixture's `.config` is a separate NixOS configuration.

- `services/docker.nix` owns Docker defaults and overrides.
- `services/alloy.nix` owns Alloy settings, Loki integration, the shared trace
  receiver, and automatic cAdvisor
  integration with Docker, including its opt-outs and supporting configuration.
- `services/cadvisor.nix` owns standalone cAdvisor behavior, prerequisites, deployment
  settings, and explicit service disabling.
- `helpers.nix` contains ordinary functions, not an automatically imported module.

To add a suite, create a `.nix` module in the matching `composition/` subdirectory that defines
`flake.lib.compositionTests.<name>` as an attribute set of boolean expectations.
Suite names are flat and unique even though files are grouped in directories.
Home Manager suites use `home-` prefixes; platform, user, and profile suites use
names such as `microvm-platform`, `matyas-user`, and `server-profile`.
Keep fixtures in that suite; neither a central import list nor separate flake-check
registration is needed. Put helper-only files outside the discovery directory or
add them to the exclusion filter.

The original tests use explicit `assert` expressions. Later cases use `check`,
which wraps the same assertion pattern. `mkSystem` creates a minimal fixture, and
`mkHome` creates a standalone Home Manager fixture. `extend` adds settings to an
existing NixOS fixture. List definitions normally concatenate;
fixtures replacing a deployment interface list use `lib.mkForce` deliberately.

## Validation boundaries

Nix is lazy. Tests force the values relevant to the behavior being checked.
`failsEvaluation` uses `deepSeq` and `tryEval` for missing-setting cases; inactive
cases force supporting configuration too. Generated Alloy text is inspected without
recursively forcing package attributes. NixOS prerequisite assertions are checked
explicitly in `config.assertions`; merely reading a service enable flag does not
enforce that list. Minimal fixtures intentionally omit boot and filesystem setup,
so this suite does not require every system-level assertion to pass.

Tracing cases cover receiver activation from native OCI container declarations,
shared receiver ownership, proxy-network prerequisites, runtime endpoint settings,
sender opt-outs, and removal of unused receiver configuration. They inspect the
generated configuration; they do not send actual traces.

All reusable NixOS and Home Manager modules are in scope. Machine-specific host
and guest deployment modules are outside this suite. Home Manager cases test
standalone tool selection, shared profile membership, shell integration, and the
unauthenticated VCS baseline; deferred development credential providers are not
implemented or tested.

Failures remain ordinary failing expectations until fixed; they are not skipped
or treated as expected successes. Run one regression test directly, for example:

```sh
nix eval --json .#lib.compositionTests.alloy.active-alloy-requires-http-interfaces
```

These tests do not build systems, boot VMs, validate Alloy configuration syntax,
test network reachability, or contact Loki. Full deployment builds and runtime
tests are separate layers. No production credentials are used.
