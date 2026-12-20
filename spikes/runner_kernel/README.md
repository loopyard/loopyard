# Spike: a runner kernel that gets its code over Tether

This is a spike, not a product change. Nothing under `runner/` or `lib/`
was touched.

## The kernel

The kernel is a Mix release (`MIX_ENV=prod mix release`, embedded mode as
Mix builds it, with consolidated protocols). It holds:

- ERTS, kernel/stdlib/crypto/public_key/ssl/asn1, Elixir and Logger
- Tether, with telemetry
- `lib/ly_kernel*`, about 670 lines:
  - `Key`: the machine key and the pin check
  - `Store`: the bundles on disk and one state file
  - `Loader`: mount and unmount a bundle
  - `Link`: the kernel contract and the state machine

The kernel speaks the `"loopyard.kernel"` contract, version 1, over Tether
TLS 1.3, with keys checked both ways.

| From | Message | What it is |
|---|---|---|
| kernel | call `{:hello, runtime, running, report}` | Server answers `:keep` or `{:run, %{"hash","size","part","name","needs"}}` |
| kernel | call `{:part, hash, n}` | Server answers `{:part, bytes}`. Pulled one at a time, resumable |
| kernel | cast `{:status, map}` | fetching, trying, good, rolled_back, refusing, cannot_run, fetch_failed |
| server | cast `{:good, hash}` | The health gate: the server saw that bundle attach on its runner contract |
| server | cast `:ask_again` | |
| server | cast `{:retry, hash}` | |

A bundle is a tar.gz with these parts:

- `manifest.json`: name, apps, start, needs (kernel/otp/elixir/tether) and a SHA-256 per file
- `lib/<app>/{ebin,priv}`
- `consolidated/*.beam`: every protocol, consolidated over the kernel's paths and the bundle's

`dev/pack.ex` builds bundles. `dev/mothership.ex` is a throwaway server. It
runs the kernel contract on :5711 and a stand-in runner contract
(`"demo.wire"`) on :5712. When a bundle attaches on :5712, the server tells
that machine's kernel `{:good, hash}`.

## Running it

```sh
export PATH=$(echo $PATH | tr ':' '\n' | grep -v ".local/share/loopyard" | paste -sd: -)
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
mix deps.get && mix compile && MIX_ENV=prod mix release --overwrite
mkdir -p /tmp/rk-ms
RELEASE_LIB=~/.local/share/loopyard/<build>/lib mix run --no-start scripts/pack.exs /tmp/rk-ms/bundles
sh scripts/demo.sh                # the state machine, steps 1-7
sh scripts/resume_and_offline.sh  # a cut transfer resumes; boot with no server
```

Everything runs in `/tmp/rk-*` on ports 5711 and 5712. The scripts stop
what they start.

## What the runs showed (2026-12-20, OTP 29 / Elixir 1.20.2, heavily loaded Mac)

**1. First boot, empty disk.** The kernel fetched, checked the hash,
unpacked, mounted and started `demo-good`. The bundle dialled the runner
contract and the server acknowledged it, so the bundle became good.

```
kernel: fetched 1d108ed60045, 53059 bytes in 1 parts, in 2 ms; hash checked and unpacked in 10 ms
mothership: status: %{"bundle" => "1d108e…", "state" => "good"}
```

**2. An application that cannot start** was rolled back at once, and the
kernel said why.

```
status: %{"from" => "1087ec…", "reason" => "demo_runner did not start: {:demo_runner, {:bad_return, …}}", "state" => "rolled_back"}
```

**3. The same hash offered again** was refused without being fetched.

```
status: %{"bundle" => "1087ec…", "reason" => "demo_runner did not start: …", "state" => "refusing"}
```

**4. A bundle that starts but never reaches the server.** The gate
(15 s here) rolled it back to the previous bundle.

```
kernel: bundle df6c1f7d85b3 rolled back to 1d108ed60045: the server did not acknowledge it within 15000 ms
```

**5. Switch to a second good build in the same VM.** The agent of the old
bundle (an OS process owned by a port) was killed by its `terminate/2`, as
`LoopyardRunner.Proc` does. Only the new bundle's agent was alive. The
pids were 9004 and 9263 (dead) and 9277 (alive).

**5b. The consolidation trap.** This is the same demo bundle packed
without its own consolidated protocols. The kernel release's `Inspect`,
`JSON.Encoder` and `String.Chars` had been consolidated without the
bundle's impls:

```
with consolidated/:    "inspect" => "#DemoRunner.Secret<name: \"x\", ...>", "json" => "{\"name\":\"x\"}", "to_string" => "secret named x"
without:               "inspect" => "%DemoRunner.Secret{name: \"x\", token: \"s3cr3t\"}",
                       "json" => "raised Protocol.UndefinedError", "to_string" => "raised Protocol.UndefinedError"
```

`@derive {Inspect, except: [:token]}` silently printed the secret. Tether's
own `Tether.Options` derives `Inspect` the same way. That is fine while
Tether is in the kernel, but it shows what a bundle-only struct would do.

**5c / resume.** The bundle was 16 MB of incompressible bytes in 62 parts
of 256 KB. On loopback, with nothing slowing it, the transfer took 57 ms,
and the hash check and unpack took 51 ms. With the server slowed to 100 ms
a part and then stopped mid-transfer:

```
downloads/c599…  5505024 bytes                 (21 whole parts on disk)
kernel: resuming c599613c29b5 at part 21 of 62
kernel: fetched c599613c29b5, 16058136 bytes in 41 parts, in 4894 ms; hash checked and unpacked in 80 ms
```

**6. No server at all.** With the server stopped and the kernel
restarted, the kernel ran its good bundle from disk, and the agent
process started. There was 0 listener on :5711.

```
kernel: running bundle c599613c29b5 (demo-big) from disk
13054 sleep 600
```

**7. The real runner.** `real-runner` contains the 89 beams of
`loopyard_runner` plus mint, mint_web_socket, hpax and castore, taken
unchanged from the installed packed build. It is 418 KB. It loaded with
`:code.atomic_load/1` in embedded mode and `:loopyard_runner` started
(status `trying`). The kernel was then killed with `-9` during the trial.
The next boot reported the rollback:

```
hello: running c599613c29b5 … report %{"from" => "032f36…", "reason" => "the machine stopped during the trial", "state" => "rolled_back"}
```

**Agents across a hard kill** (plain `erl`, a port to `sleep` and a port to
`cat`, then `kill -9` of the VM):

- `sleep` survived, reparented to pid 1.
- `cat` exited, because stdin hit EOF.

Agents are `loopyard runner acp -- …` processes that read stdin, so they
end either way. On an orderly stop, `Proc.terminate/2` kills the whole
tree.

## Traps found, with the fix in this code

1. **ETF manifest.** `binary_to_term(_, [:safe])` refused an ETF manifest
   because it named the bundle's app, an atom the kernel has never seen.
   The manifest is now JSON, and atoms come only from a manifest whose hash
   has been checked.
2. **Embedded mode does not autoload.** Unmounting by deleting the
   bundle's consolidated `Inspect` left none loaded. Logger then crashed
   inspecting, and the kernel VM died. The kernel's own copies are now
   loaded over the bundle's (`:code.get_object_code` + `load_binary`); none
   is ever deleted first. All of a bundle's modules are loaded up front
   with `atomic_load`, which works in both modes and fails as one unit.
3. **Consolidation** (see 5b). A bundle carries protocols consolidated over
   the kernel's paths and its own. That is exact because the manifest pins
   the kernel's Elixir and Tether.
4. **Tether fingerprint.** The MD5s of Tether's 42 modules were identical
   between the installed build and this spike's separate build. So
   `needs.tether` can be checked exactly, with no bookkeeping of refs.
5. **Private key in a crash report.** A malformed `socket:` option made
   `Tether.Options` crash, and the crash report printed the machine's
   private key bytes. `@derive Inspect, except: [:identity]` does not cover
   the key passed in `socket: [certs_keys: …]`. That is worth a Tether
   issue.
6. **Bundle bytes are not reproducible.** The tar entries carry the time
   they were packed, so each pack gives a new hash. Production packing
   should fix the mtime.
7. **Today's packed binary carries stale libraries.** The unpacked
   `2.0.0-dev-eba19dabdc4a` has castore 1.0.19 and 1.0.22, five hyperkits
   and `hermetic-0.1.0`, because `release --overwrite` leaves old lib folders
   and `pack/1` tars all of `lib`. It also ships mint 1.9.0 from the server's
   lock, while `runner/mix.lock` says 1.11.0. So a bundle must be cut from the
   server release, not from `runner/_build`.

## What still rests on reasoning only

- Loading a beam built by a newer OTP. The OTP docs say compiled code
  "can be loaded on at least two subsequent releases" and "loading on
  previous releases is not supported"
  (https://www.erlang.org/doc/system/misc.html). `needs` refuses that case
  before fetching.
- The relay path. Kernel ALPN `"loopyard.kernel"` would be routed by
  `Loopyard.Remote.by_alpn`, which already exists.
- The kernel's own upgrade.
- Join over the kernel contract.
- The `acp`/`mcp` subcommands booting the good bundle from disk.
