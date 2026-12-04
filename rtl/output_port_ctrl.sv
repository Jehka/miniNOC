// output_port_ctrl.sv -- per-output allocation + credit counter (spec v0.4 sec 3)
//
// v0.4 splits allocation from traversal so nothing that depends on this cycle's
// arbitration reaches an input's pop:
//   ALLOCATE  (cycle t)  : while unlocked, round-robin over SOP heads routed
//                          here; the winner is written to owner_q / locked_q.
//   TRAVERSE  (t+1 ..)   : send_o = locked_q && credit; the switch pops the
//                          owner's head when send_o is set and the head is valid.
//   RELEASE              : on the owner's EOP transfer. In that same cycle the
//                          next owner may be allocated (chained, no bubble);
//                          the current owner is masked and the scan starts at
//                          owner + 1, exactly as if the pointer had already moved.
//   CREDITS              : cnt = free slots in the consumer's buffer. -1 per
//                          transfer, +1 per credit_i pulse. INF = consumer that
//                          is always ready (SINK): no counter.
// Every output of this module is a register except send_o, which is a 2-input
// AND of registers.
module output_port_ctrl
  import noc_pkg::*;
#(
  parameter int N       = N_IN,
  parameter int CREDITS = 16,        // consumer buffer depth
  parameter bit INF     = 1'b0,      // 1 = consumer always ready (no credit counter)
  localparam int IW = $clog2(N),
  localparam int CW = $clog2(CREDITS + 1)
) (
  input  logic          clk,
  input  logic          rst_n,
  input  logic [N-1:0]  req_i,      // input i: valid SOP head flit routed here
  input  logic          xfer_i,     // owner's head popped this cycle (send_o && valid)
  input  logic          eop_i,      // that flit is the packet's last
  input  logic          credit_i,   // consumer freed one buffer slot
  output logic [IW-1:0] owner_o,
  output logic          send_o,     // owner may pop this cycle
  output logic          locked_o
);
  logic          locked_q;
  logic [IW-1:0] owner_q, ptr_q;
  logic          done, any;
  logic [IW-1:0] start, pick;
  logic [N-1:0]  req_m;

  assign done = xfer_i && eop_i;

  // Owner is masked: its own next packet waits behind the round robin like any
  // other input (and a header-only packet being popped now still shows SOP).
  always_comb begin
    req_m = req_i;
    if (locked_q) req_m[owner_q] = 1'b0;
  end
  assign start = done ? ((int'(owner_q) == N-1) ? '0 : owner_q + 1'b1) : ptr_q;

  // round-robin scan from start
  always_comb begin
    automatic int idx;
    pick = '0;
    for (int k = N-1; k >= 0; k--) begin
      idx = int'(start) + k;
      if (idx >= N) idx -= N;
      if (req_m[idx]) pick = IW'(idx);
    end
  end
  assign any = |req_m;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      locked_q <= 1'b0;
      owner_q  <= '0;
      ptr_q    <= '0;
    end else if (!locked_q) begin
      if (any) begin locked_q <= 1'b1; owner_q <= pick; end
    end else if (done) begin
      ptr_q <= start;                                // owner + 1
      if (any) owner_q  <= pick;                     // chained: stay locked
      else     locked_q <= 1'b0;
    end
  end

  generate
    if (INF) begin : g_inf
      assign send_o = locked_q;
      logic unused_credit;
      assign unused_credit = credit_i;
    end else begin : g_cnt
      logic [CW-1:0] cnt_q;          // free slots in the consumer's buffer
      always_ff @(posedge clk) begin
        if (!rst_n) cnt_q <= CW'(CREDITS);
        else        cnt_q <= cnt_q - CW'(xfer_i) + CW'(credit_i);
      end
      assign send_o = locked_q && (cnt_q != '0);
`ifndef SYNTHESIS
      always_ff @(posedge clk) if (rst_n)
        assert (cnt_q <= CW'(CREDITS)) else $error("output_port_ctrl: credit overflow");
`endif
    end
  endgenerate

  assign owner_o  = owner_q;
  assign locked_o = locked_q;

`ifndef SYNTHESIS
  always_ff @(posedge clk) if (rst_n) begin
    assert (!xfer_i || send_o) else $error("output_port_ctrl: transfer without send");
  end
`endif
endmodule
