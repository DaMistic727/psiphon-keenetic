# Field Test Protocol: Keenetic / Netcraze NDM Proxy (`experimental`)

> **Status: EXPERIMENTAL — Not yet verified on physical Keenetic/Netcraze hardware.**
> Unit and integration tests in CI validate `sbin/psiphon-ndm` against a mock `ndmc`
> binary. Physical-router verification is required before removing the `experimental` label.

## Prerequisites

- Keenetic or Netcraze router running **KeeneticOS / NetcrazeOS >= 3.9** (test matrix: `3.9.x`, `4.x`, `5.x`)
- Entware installed on USB storage with `psiphon-keenetic >= 0.4.0` running and `psiphon status --strict` returning `CONNECTED`
- KeeneticOS **Proxy Client** component (`proxy`) installed via Web UI (`Management -> System Settings -> Component Options`)
- SSH / console access to the router

## Safety Invariants to Confirm on Hardware

1. `psiphon ndm setup` **never** runs `ip policy` or `ip global` — existing routing policies remain untouched.
2. `psiphon ndm setup` **never** enables `proxy socks5-udp` (Psiphon SOCKS5 is TCP-only).
3. `psiphon ndm setup` **never** overwrites an existing foreign `Proxy<N>` interface (e.g., created by `awg-manager`, `XKeen`, `Hydra`, or manually).
4. `psiphon ndm remove` deletes **only** the `Proxy<N>` interface whose description matches `psiphon-keenetic (<instance>)`.

## Step-by-Step Verification Checklist

### 1. Capability Detection & Coexistence Check
```sh
psiphon ndm status
```
Verify output:
- `experimental=1`
- `ndmc=available`
- `os_version=<actual firmware>`
- `proxy_component=1`
- `capable=1`
- `coexisting=...` accurately lists any installed `xkeen`, `awg-manager`, `firc`, or `hydra` without modifying them.

### 2. Baseline Routing Policies Snapshot
Before running `setup`, capture current NDM policies:
```sh
ndmc -c "show running-config" > /tmp/ndm-before.cfg
```

### 3. Setup Loopback NDM Proxy
```sh
psiphon ndm setup --yes
ndmc -c "show interface Proxy0"
```
Verify:
- `Proxy<N>` (e.g., `Proxy0`, or `Proxy1` if `Proxy0` was occupied) has:
  - `description "psiphon-keenetic (default)"`
  - `proxy protocol socks5`
  - `proxy upstream 127.0.0.1 10810`
  - state `up`
- Diff `/tmp/ndm-before.cfg` against `ndmc -c "show running-config"`: **zero** changes to `ip policy` or `ip global` blocks.
- Confirm idempotency by running `psiphon ndm setup --yes` a second time and verifying no duplicate `Proxy<N+1>` is created.

### 4. Loopback Upstream & Routing-Loop Verification (CRITICAL)
1. In Keenetic Web UI (`Internet -> Connection Priorities`), create a **test policy** (e.g. `PsiphonTest`) containing `Proxy<N>` and assign **one test LAN device** to it.
2. **Do NOT route the router's own local traffic** through `Proxy<N>` (verify `psiphon-tunnel-core` outbound connections continue using WAN/ISP directly and do not loop into `Proxy<N>`!).
3. From the test LAN device:
   - Check external IP (`curl -s https://www.cloudflare.com/cdn-cgi/trace`) — matches `psiphon status` `exit_ip`.
   - Verify TCP browsing / HTTPS works smoothly.
   - Verify `psiphon status` stays `CONNECTED` with zero CPU spike or routing loop.
4. Trigger a tunnel rotation (`psiphon rotate`) and confirm the test LAN device reconnects cleanly through the new exit IP without recreating `Proxy<N>`.

### 5. Coexistence Test (if applicable)
If `awg-manager`, `FIRC`, `XKeen`, or `Hydra` is installed on the router:
- Confirm their existing tunnels, `Proxy<N>` slots, and routing policies continue working normally before, during, and after `psiphon ndm setup` and `psiphon ndm remove`.

### 6. Multi-Instance Test (Optional)
```sh
psiphon instance create ai --socks-port 10820
psiphon -i ai start
psiphon -i ai ndm setup --yes
```
Verify `ai` allocates the next free `Proxy<M>` bound to `127.0.0.1 10820` without affecting `default`'s `Proxy<N>`.

### 7. Clean Removal & Rollback
1. Remove the test LAN device from `PsiphonTest` in Keenetic Web UI.
2. Run:
```sh
psiphon ndm remove --yes
psiphon ndm status
```
Verify:
- Owned `Proxy<N>` is removed from `ndmc -c "show running-config"`.
- Any foreign `Proxy<K>` and all user routing policies remain intact.
- Running `psiphon ndm remove --yes` a second time exits `0` cleanly (idempotent).
