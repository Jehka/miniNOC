# miniNOC formal proofs (v0.4: registered allocation + credits)

Setup (once, in a venv): `pip install yowasp-yosys z3-solver yices-solver`

| Unit | Run | Proven for all time (BMC from reset + k-induction) | Bugs injected (`mut/`) |
|---|---|---|---|
| `output_port_ctrl` (N=9, 4 credits) | `bash run.sh` | P1 sends only while locked with a credit; P2 owner fixed until its last flit; P3 consumer buffer never overflows; P4 work-conserving; P5 a waiting input sees at most 8 other packets complete (cover: 8 is reached, so the bound is tight) | 6: m1, m3, m4, m6 caught here; m2 caught at switch level; m5 passes **by design** (see findings) |
| `noc_switch` | `SIZE=small bash run.sh` (3x4, seconds), `SIZE=mid bash run.sh` (5x6, about a minute), `bash run.sh` (full 9x10: long, see below) | **Proven for all time on 3x4 (4- and 16-entry consumers) and 5x6.** Full 9x10: base case passes; the induction step did not finish in 20 min on the dev sandbox (v0.3's took 2.5 min). C1 a push never finds its consumer full (credits are sound); S2 no interleaving, framing preserved; S3 each packet leaves on the output its DST_ID selects (9-15 to SINK); S4 per-input order, none dropped or duplicated; S5 one output per flit per cycle | 7: six caught; m5 passes **by design** (see findings) |
| `rr_arbiter` (N=9) | `bash run.sh` | v0.3 unit, still in the repo but no longer used by `output_port_ctrl` in v0.4 | 3, all caught |

Switch bug: `MUT=mut/m1_output_port_ctrl_fv.sv EXTRA=-DNO_HELPER SIZE=small bash run.sh`.
Port bug: `DUT=mut/m1.sv EXTRA=-DNO_HELPER bash run.sh`.
Reachability: `EXTRA=-DCOVER SIZE=small bash run.sh cover` (switch, 5 goals, including a consumer
buffer filling up and two header-only packets pushed on consecutive cycles to one output, so there is no gap
between packets), and `EXTRA=-DCOVER bash run.sh cover` (port).

## Structural check: the v0.3 loop is gone
In the flattened v0.4 switch, the combinational input cone of every input's pop (`h_ready`) contains only
`locked_q`, `owner_q` and `cnt_q` of the 10 output ports, and the AND that forms `send_o`. No head flit,
route or arbiter output reaches it. (Yosys: `select w:h_ready %ci*:-$dff,...`.)

## Findings
- **v0.3 L1:** the `route[owner[o]] == o` compare in the v0.3 `h_ready` loop was provably redundant.
  Removing it took 13 to 12 logic levels but did not raise Fmax (72.3 to 70.8 MHz, Vivado 2025.2,
  branch `exp/drop-route-check`). The loop was wire-dominated, which motivated v0.4.
- **v0.4 switch m5:** requiring a SOP head for a request is redundant for safety. A body flit's route
  always names the output its own input already holds, and that output is locked to it. Kept in the RTL
  because it states the rule and costs nothing now that it is off the critical path.
- **v0.4 port m5:** the release pointer is redundant for the fairness bound. With chained re-allocation,
  an output only falls idle when nobody is waiting, so the pointer only decides the first grant after
  idle, and the bound of 8 holds without it.

## Method notes
- The RTL is not modified. The scripts make Yosys-compatible copies: package import moved to file scope,
  `assert ... else $error` compiled out with `-DSYNTHESIS` (the harnesses restate what matters).
- **Data abstraction (switch only):** proven with a 16-bit payload and DST at [15:12]. The switch only
  looks at sop, eop and DST, and every flit carries the environment's source ID and sequence number.
- **Credit depth:** proven with 4-entry consumers (the memory queue's real depth) and, on 3x4, with
  16-entry consumers (the RX FIFOs' real depth). Use `CAP=16 SIZE=small bash run.sh` for the latter.
- The helper invariants (lock, skid, credit accounting, register ranges) only make induction go through;
  they are not claims.

## Not yet proven
- **Full 9x10 v0.4 switch:** the induction step is still open (run `bash run.sh` overnight). The RTL is
  parameterized by `N_EP`, and the same harness and invariants prove the 3x4 and 5x6 instances.
- Deadlock freedom / bounded wait for the switch as a whole (the port-level bound P5 is proven).
- Message-dependent deadlock across the memory request/response path (noc_top level).
