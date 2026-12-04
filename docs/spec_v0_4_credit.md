# miniNOC v0.4 — Registered allocation with credit-based flow control

Status: draft for review · Author: Jehkaran Singh · Applies to: Track A switch (`noc_switch` and its neighbours)

**Goal:** remove the combinational arbitration loop that limits v0.3 to 72–74 MHz on xc7z020-1, without
changing the endpoint interface (section 3 of `mini_NOC_Complete.md`). The target is 100 MHz. The number
that matters is whatever the routed design measures, reported as a range over several placement runs.

## 1. Why v0.3 is stuck

The critical path is entirely inside the switch:

```
skid d0 DST  ->  route_decode  ->  10 x rr_arbiter  ->  owner  ->  h_ready[i]  ->  skid CE (66 FFs)
   (input j)                                                          (input i)
```

One input's destination decides whether *another* input is popped, in the same cycle, and that decision
fans out to the clock enables of a 66-bit register. Measured on Vivado 2025.2: 13 logic levels, 82% routing,
Fmax 72.3 MHz.

Two facts set the design:

- **Downstream backpressure is not part of the loop.** Every consumer's `ready` is already a register:
  the RX FIFOs and the memory request queue use `!full`, and SINK is always ready.
- **Removing logic does not help.** The formal lemma L1 showed the `route[owner[o]] == o` term is
  redundant. Removing it cut one logic level but Fmax went 72.3 to 70.8 MHz, within placement noise
  (branch `exp/drop-route-check`). The path is wire-dominated, so it has to be cut with a register, not
  trimmed.

## 2. The change in one paragraph

Split the switch into two stages, as most on-chip routers do. **Allocation (cycle t):** each unlocked output
arbitrates among the heads that request it and records the winner in `owner_q` / `locked_q`. Nothing else
depends on that decision in cycle t. **Traversal (cycle t+1 onward):** an input is popped only when a
registered lock says it owns an output *and* that output's credit counter is non-zero. The flit goes through
the crossbar mux into an output register. Because the pop now depends only on registers, the
route -> arbiter -> pop -> CE chain no longer exists. The output register means the switch can no longer see
the consumer's `ready` in the same cycle. So it keeps a **credit counter** per output (free slots downstream),
and consumers return one credit per flit they remove.

```
 cycle:        t                     t+1                         t+2              t+3 .. t+4
          [ALLOCATE]            [TRAVERSE]                   [OUTPUT REG]      [CREDIT RETURN]
   route+arbitrate -> owner_q   pop if locked_q & cnt>0      flit written      consumer pops,
   (ends at a register)         cnt <= cnt - 1               into RX FIFO      credit pulse -> cnt+1
```

## 3. Rules (normative for v0.4)

**3.1 Allocation.** For output o, `req[o][i] = h_valid[i] && h_sop[i] && route[i] == o`. Only a head flit
that starts a packet may request. While `!locked_q[o]`, the round-robin winner is written to `owner_q[o]` and
`locked_q[o] <= 1` at the end of the cycle. The pointer rule is unchanged: on release, `rr_ptr <= owner + 1`.

**3.2 Chained re-allocation (no bubble).** In the cycle the owner's EOP flit is popped, the output may
allocate its next owner in the same cycle. The current owner is masked out of that arbitration. `locked_q`
stays 1 and `owner_q` takes the new winner, so back-to-back packets to one output lose no cycle. If no one
else is requesting, `locked_q <= 0`.

**3.3 Traversal.** `pop[i] = h_valid[i] && OR_o( locked_q[o] && owner_q[o] == i && cnt[o] != 0 )`.
`h_valid` is the skid's `v0`, a register. When `pop[i]` fires for output o: `out_q[o] <= h_flit[i]`,
`out_v_q[o] <= 1`, `cnt[o] <= cnt[o] - 1` (plus any credit returning in the same cycle).

**3.4 Credits.** Each consumer returns a one-cycle, registered `credit` pulse for every flit it removes from
its input buffer:

| Output | Consumer buffer | Initial credits | Credit pulse when |
|---|---|---|---|
| 0–7 | endpoint RX FIFO (`FIFO_DEPTH`) | `FIFO_DEPTH` | the RX FIFO pops |
| 8 (MEM) | memory request queue | queue depth (now 4, was 2) | the memory adapter accepts a flit |
| 9 (SINK) | none | unlimited (counter disabled) | — |

`cnt[o] = credits_init - (flits in the output register or the buffer)`. That is a formal invariant
(section 6); it guarantees no buffer ever overflows.

**3.5 Buffer sizing.** The credit round trip is 4 cycles: pop at t, written at t+1, earliest consumer pop at
t+2, credit registered at t+3, usable at t+4. A consumer buffer of at least 4 entries sustains one flit per
cycle. RX FIFOs (16) are fine. **The memory request queue goes from 2 to 4 entries.** At 2 it would cap
memory writes at half rate. `FIFO_DEPTH=2` still works but caps that endpoint's receive rate at 2 flits per
4 cycles. The regression keeps it as a stress case.

## 4. What changes in the contract

- **Section 3 (endpoint interface): unchanged.** The user-side tx/rx ready/valid semantics are identical,
  so existing testbenches and software need no changes.
- **Section 6 (arbitration):** lock-on-grant stays, but the grant takes effect one cycle later (3.1). The
  "offered flit never changes while stalled" rule no longer applies at switch outputs: an output never
  stalls, it only pushes when it holds a credit. It is replaced by "never push without a credit".
- **Section 7 (backpressure):** the switch-to-consumer link becomes push + credit return, not ready/valid.
  `in_ready = !full` stays at the TX side.
- **Section 17 (core invariant): unchanged.** No drop, duplication, reordering or interleaving. Fairness
  bound: still N_IN − 1 packets.
- **Latency:** +2 cycles per packet at zero load (allocation + output register). Throughput: one flit per
  cycle per output, no inter-packet bubble (3.2).

## 5. Module changes

| Module | Change |
|---|---|
| `output_port_ctrl` | `owner_o = owner_q` only (no combinational `gnt_idx` path out); allocation writes `owner_q`/`locked_q`; chained re-allocation (3.2); requests restricted to SOP heads; new `cnt` credit counter and `credit_i` input |
| `noc_switch` | `h_ready` from registers only (3.3); per-output output register `out_q`/`out_v_q`; ports: `out_ready` becomes `credit_i` |
| `rr_arbiter` | no longer used by `output_port_ctrl`: the round-robin scan, with the owner masked and the start at owner + 1 for chained re-allocation, now lives inside `output_port_ctrl`. Kept in the repo with its unit test |
| `endpoint_port` | RX side: `sw_rx_ready` removed; `sw_rx_credit` = registered pulse on RX FIFO pop |
| `noc_top` | mem request queue `DEPTH 2 -> 4`, plus a credit pulse when the adapter accepts; SINK credit tied off (unlimited) |
| `noc_pkg` | add `CREDIT_W` (enough bits for the deepest consumer) |
| `skid_reg`, `route_decode`, `memory_adapter`, `sync_fifo` | unchanged |

Area estimate: 10 x 66 output-register FFs (660 FFs) plus 10 small counters, under 1% of the XC7Z020 flip-flops (106,400).

## 6. Verification plan

1. **Simulation:** `make all` unchanged. The endpoint interface is the same, so `tb_noc_top`,
   `tb_zed_selftest` and `tb_n1_bridge` must pass as they are. Add one directed test of
   back-to-back packets to one output, checking for no bubble (3.2).
2. **Formal (update `formal/noc_switch`):** keep S2–S5 (no interleaving, routing, integrity, single output).
   Replace S1 with **C1** "no push without a credit" and **C2** "a consumer buffer never overflows" (the
   harness models each consumer as a FIFO with a free-running, arbitrary pop that returns credits). Add the
   counter invariant from 3.4 as an inductive helper. Re-run the bug injections, and add two new bugs:
   credit decrement missing, and re-allocation that does not mask the owner.
3. **Port fairness (update `formal/output_port_ctrl`):** the at-most-8-packets bound still holds.
4. **Timing:** run `fpga/build.tcl` at 100 MHz (and 70 MHz for comparison) under 3–4 placement directives
   for both v0.3 and v0.4. Report the Fmax range, logic levels and routing share of each worst path.
5. **Load-latency (Track 1):** rerun the same traffic sweep on v0.4. The two curves, together with the
   Fmax ranges, are the paper's main result.

## 7. Open decisions

- **Where the new critical path will be.** Likely candidates: (a) DST -> arbiter -> `owner_q` (the old
  path, now ending at a register instead of a 66-bit enable fan-out), or (b) `owner_q` -> 9:1 x 66 crossbar
  mux -> output register. If (a) still limits Fmax, the next step is to register `route` per input before
  arbitration (a third stage, +1 cycle).
- **Credit counter width per output:** 5 bits covers `FIFO_DEPTH` up to 16; parameterize from `FIFO_DEPTH`.
- **Memory queue depth:** 4 is the minimum for full rate (3.5); keep it at 4 unless the adapter changes.
