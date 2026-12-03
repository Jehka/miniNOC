// fv_output_port_ctrl.sv -- formal harness for miniNOC output_port_ctrl (N = 9).
//
// Environment (how noc_switch drives one output port):
//   A1  a head flit that is offered to this output but not taken stays put:
//       if req[i] and input i did not transfer this cycle, then next cycle
//       req[i] is still set and eop[i] is unchanged (FIFO head is stable).
//
// Properties:
//   P1  stall stability: a stalled flit stays offered, from the same input
//   P2  lock stability: while locked, the owner never changes until its eop transfers
//   P3  no interleaving: every transfer is from the owner (no mid-packet switch)
//   P4  no transfer without a valid head flit from that input
//   P5  work conservation: unlocked with a request pending => some input selected
//   P6  packet-level fairness: while input W waits, at most N-1 other packets
//       complete before W owns the port
module fv_output_port_ctrl(input wire clk);
  localparam int N  = 9;
  localparam int IW = $clog2(N);

  reg rst_n = 1'b0;
  always @(posedge clk) rst_n <= 1'b1;

  (* anyseq *) wire [N-1:0] req;
  (* anyseq *) wire [N-1:0] eop;
  (* anyseq *) wire         out_ready;

  wire [IW-1:0] owner;
  wire          have, out_valid, locked;

  output_port_ctrl #(.N(N)) dut (
    .clk(clk), .rst_n(rst_n), .req_i(req), .eop_i(eop), .out_ready_i(out_ready),
    .owner_o(owner), .have_o(have), .out_valid_o(out_valid), .locked_o(locked));

  wire xfer = out_valid && out_ready;
  wire done = xfer && eop[owner];

  // ---------------- environment ----------------
  reg [N-1:0] req_q, eop_q, taken_q;
  reg         past_ok = 1'b0;
  always @(posedge clk) begin
    past_ok <= rst_n;
    req_q   <= req;
    eop_q   <= eop;
    taken_q <= xfer ? (1 << owner) : '0;
  end
  genvar g;
  generate for (g = 0; g < N; g++) begin : env
    always @* if (rst_n && past_ok && req_q[g] && !taken_q[g])
      assume (req[g] && eop[g] == eop_q[g]);                              // A1
  end endgenerate

  // ---------------- P1: stall stability ----------------
  reg          stall_q = 1'b0;
  reg [IW-1:0] stall_owner_q;
  always @(posedge clk) begin
    stall_q       <= rst_n && out_valid && !out_ready;
    stall_owner_q <= owner;
  end
  always @* if (rst_n && stall_q) assert (out_valid && owner == stall_owner_q);

  // ---------------- P2/P3: lock stability, no interleaving ----------------
  reg          lk_q = 1'b0;
  reg [IW-1:0] lk_owner_q;
  reg          lk_done_q;
  always @(posedge clk) begin
    lk_q       <= rst_n && locked;
    lk_owner_q <= owner;
    lk_done_q  <= done;
  end
  // owner held from one locked cycle to the next unless the packet finished
  always @* if (rst_n && lk_q && !lk_done_q && have) assert (locked && owner == lk_owner_q);   // P2
  always @* if (rst_n && locked && xfer) assert (owner == lk_owner_q || !lk_q || lk_done_q);    // P3

  // ---------------- P4/P5 ----------------
  always @* if (rst_n) begin
    assert (!out_valid || req[owner]);                     // P4
    assert (!have || owner < N);
    assert (locked || !(|req) || have);                    // P5
  end

  // ---------------- P6: packet-level fairness ----------------
  (* anyconst *) wire [IW-1:0] W;
  always @* assume (W < N);

  wire w_owns = have && owner == W;
  reg [IW:0] others;
  always @(posedge clk) begin
    if (!rst_n || !req[W] || w_owns) others <= '0;
    else if (done)                   others <= others + 1'b1;
  end
  always @* if (rst_n) assert (others <= N-1);              // P6

`ifdef COVER
  // Reachability: the P6 bound is tight (W really can wait behind N-1 packets),
  // and a stalled multi-flit packet can complete.
  always @* if (rst_n) cover (others == N-1);
  always @* if (rst_n) cover (lk_q && !lk_done_q && done && stall_q);
`endif

`ifndef NO_HELPER
  // Inductive strengthening (not a claim in itself). ptr is tied to
  // dut.u_arb.rr_ptr by the run script. While W waits:
  //   unlocked:          others + dist(ptr, W)          <= N-1
  //   locked by o != W:  others + 1 + dist(o+1, W)      <= N-1
  (* keep *) wire [IW-1:0] ptr;
  wire [IW-1:0] onext = (owner == N-1) ? '0 : owner + 1'b1;
  wire [IW:0] d_ptr = (W >= ptr)   ? (W - ptr)   : (W + N - ptr);
  wire [IW:0] d_own = (W >= onext) ? (W - onext) : (W + N - onext);
  always @* if (rst_n) begin
    assert (ptr < N);
    if (req[W] && !w_owns) begin
      if (!locked) assert (others + d_ptr <= N-1);
      else         assert (others + 1 + d_own <= N-1);
    end
  end
`endif
endmodule
