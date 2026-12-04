// fv_noc_switch.sv -- formal harness for the miniNOC v0.4 noc_switch
// (registered allocation + credit-based outputs, docs/spec_v0_4_credit.md).
//
// Every flit is tagged by the environment: data[11:8] = source input, data[3:0] =
// that input's flit sequence number (mod 16). DST (data[15:12] in the narrowed
// formal package) is free. The switch is data-independent apart from sop, eop and
// DST, so proving it on 16-bit data covers the 64-bit design.
//
// Environment (assumptions):
//   E1  ready/valid at the inputs: an offered flit that is not accepted stays
//       offered, unchanged
//   E2  framing: an input's first flit, and the first after an eop, has sop=1;
//       flits inside a packet have sop=0
//   E3  tags as above
//   Consumers: each non-SINK output feeds a buffer of CAP entries that drains at
//   arbitrary times and returns one registered credit per flit removed (exactly
//   what endpoint_port and the memory queue do). SINK accepts everything.
//
// Properties:
//   C1  credits are sound: a push never finds its consumer's buffer full
//   S2  no interleaving: inside a packet, an output carries one source only, and
//       framing is preserved (sop only between packets)
//   S3  routing: a packet leaves on the output its DST_ID selects (9..15 -> SINK)
//   S4  integrity: each input's flits leave in order, none dropped or duplicated
//   S5  an input's flit leaves on at most one output per cycle
import noc_pkg::*;
module fv_noc_switch(input wire clk);
`ifndef CAP
  `define CAP 4
`endif
  localparam int CAP = `CAP;          // consumer buffer depth (= credits)
  localparam int CW  = $clog2(CAP + 1);

  reg rst_n = 1'b0;
  always @(posedge clk) rst_n <= 1'b1;

  (* anyseq *) wire [N_IN-1:0][FLIT_W-1:0] in_flit;
  (* anyseq *) wire [N_IN-1:0]             in_valid;
  (* anyseq *) wire [N_OUT-1:0]            c_try;     // consumer wants to drain
  wire [N_IN-1:0]              in_ready;
  wire [N_OUT-1:0][FLIT_W-1:0] out_flit;
  wire [N_OUT-1:0]             out_valid;
  wire [N_IN-1:0]              bad_dst;
  reg  [N_OUT-1:0]             credit_q;

  noc_switch #(.EP_CREDITS(CAP), .MEM_CREDITS(CAP)) dut (.clk(clk), .rst_n(rst_n),
    .in_flit(in_flit), .in_valid(in_valid), .in_ready(in_ready),
    .out_flit(out_flit), .out_valid(out_valid), .credit_i(credit_q),
    .bad_dst_o(bad_dst));

  function automatic [3:0] f_src(input [FLIT_W-1:0] f); f_src = f[11:8]; endfunction
  function automatic [3:0] f_seq(input [FLIT_W-1:0] f); f_seq = f[3:0];  endfunction
  function automatic       f_sop(input [FLIT_W-1:0] f); f_sop = f[FLIT_W-1]; endfunction
  function automatic       f_eop(input [FLIT_W-1:0] f); f_eop = f[FLIT_W-2]; endfunction
  function automatic [3:0] f_dst(input [FLIT_W-1:0] f); f_dst = f[H_DST_HI:H_DST_LO]; endfunction

  // ---------------- input environment ----------------
  reg [N_IN-1:0]             in_open;
  reg [N_IN-1:0][3:0]        in_seq;
  reg [N_IN-1:0]             stall_q;
  reg [N_IN-1:0][FLIT_W-1:0] stall_flit_q;

  genvar gi;
  generate for (gi = 0; gi < N_IN; gi++) begin : env
    wire acc = in_valid[gi] && in_ready[gi];
    always @(posedge clk) begin
      if (!rst_n) begin
        in_open[gi] <= 1'b0; in_seq[gi] <= 4'd0; stall_q[gi] <= 1'b0;
      end else begin
        stall_q[gi]      <= in_valid[gi] && !in_ready[gi];
        stall_flit_q[gi] <= in_flit[gi];
        if (acc) begin
          in_seq[gi]  <= in_seq[gi] + 1'b1;
          in_open[gi] <= !f_eop(in_flit[gi]);
        end
      end
    end
    always @* if (rst_n) begin
      if (stall_q[gi]) assume (in_valid[gi] && in_flit[gi] == stall_flit_q[gi]);  // E1
      if (in_valid[gi]) begin
        assume (f_sop(in_flit[gi]) == !in_open[gi]);                              // E2
        assume (f_src(in_flit[gi]) == gi && f_seq(in_flit[gi]) == in_seq[gi]);    // E3
      end
    end
  end endgenerate

  // ---------------- consumers + credits ----------------
  reg [N_OUT-1:0][7:0] occ;              // consumer buffer occupancy (wide enough for any CAP)
  genvar go;
  generate for (go = 0; go < N_OUT; go++) begin : cons
    if (go == SINK_PORT) begin : g_sink
      always @(posedge clk) begin occ[go] <= 8'd0; credit_q[go] <= 1'b0; end
    end else begin : g_buf
      wire pop = c_try[go] && occ[go] != 0;
      always @(posedge clk) begin
        if (!rst_n) begin occ[go] <= 8'd0; credit_q[go] <= 1'b0; end
        else begin
          occ[go]      <= occ[go] + out_valid[go] - pop;
          credit_q[go] <= pop;
        end
      end
      always @* if (rst_n) begin
        assert (occ[go] <= CAP);                                                  // C1
        if (out_valid[go]) assert (occ[go] < CAP);   // C1: room before the push (FIFO in_ready = !full)
      end
    end
  end endgenerate

  // ---------------- output-side checks (a push is a transfer) ----------------
  reg [N_OUT-1:0]       out_open;
  reg [N_OUT-1:0][3:0]  out_src;
  reg [N_IN-1:0][3:0]   out_seq;

  generate for (go = 0; go < N_OUT; go++) begin : chk
    wire [FLIT_W-1:0] f = out_flit[go];
    wire [3:0] dsel = (f_dst(f) <= MEM_PORT) ? f_dst(f) : SINK_PORT;
    always @(posedge clk) begin
      if (!rst_n) out_open[go] <= 1'b0;
      else if (out_valid[go]) begin
        out_open[go] <= !f_eop(f);
        if (f_sop(f)) out_src[go] <= f_src(f);
      end
    end
    always @* if (rst_n && out_valid[go]) begin
      assert (f_sop(f) == !out_open[go]);                                         // S2 framing
      if (out_open[go]) assert (f_src(f) == out_src[go]);                         // S2 no interleave
      if (f_sop(f)) assert (dsel == go);                                          // S3
      assert (f_src(f) < N_IN && f_seq(f) == out_seq[f_src(f)]);                  // S4 order
    end
  end endgenerate

  generate for (gi = 0; gi < N_IN; gi++) begin : seqchk
    wire [N_OUT-1:0] hit;
    genvar o2;
    for (o2 = 0; o2 < N_OUT; o2++) begin : h
      assign hit[o2] = out_valid[o2] && f_src(out_flit[o2]) == gi;
    end
    always @* if (rst_n) assert ((hit & (hit - 1'b1)) == '0);                    // S5
    always @(posedge clk) begin
      if (!rst_n)    out_seq[gi] <= 4'd0;
      else if (|hit) out_seq[gi] <= out_seq[gi] + 1'b1;
    end
    // S4 no loss: at most 2 flits in the input slice + 1 in an output register
    always @* if (rst_n) assert (4'(in_seq[gi] - out_seq[gi]) <= 4'd3);
  end endgenerate

`ifdef COVER
  wire [N_OUT-1:0] c_x = out_valid;
  reg              prev_sop0 = 1'b0;      // output 0 pushed a header last cycle
  always @(posedge clk) prev_sop0 <= out_valid[0] && f_sop(out_flit[0]);
  always @* if (rst_n) begin
    cover (out_seq[0] == 4'd3);                                   // 3 flits from input 0 delivered
    cover ((c_x & (c_x - 1'b1)) != '0);                           // two outputs push in one cycle
    cover (c_x[SINK_PORT] && f_eop(out_flit[SINK_PORT]));         // a packet completes into SINK
    cover (occ[0] == CAP);                                        // a consumer buffer fills up
    cover (prev_sop0 && out_valid[0] && f_sop(out_flit[0]));    // header-only packets back to back, no bubble
  end
`endif

`ifndef NO_HELPER
  // ---------------- inductive strengthening (not claims) ----------------
  (* keep *) wire [N_IN-1:0]              p_hv, p_v1, p_open;
  (* keep *) wire [N_IN-1:0][FLIT_W-1:0]  p_h, p_d1;
  (* keep *) wire [N_IN-1:0][OUT_IW-1:0]  p_route;
  (* keep *) wire [N_OUT-1:0]             p_lk;
  (* keep *) wire [N_OUT-1:0][IN_IW-1:0]  p_own;
  (* keep *) wire [N_OUT-1:0][CW-1:0]     p_cnt;
  (* keep *) wire [N_OUT-1:0][IN_IW-1:0]  p_ptr;

  // flits of input i currently in an output register
  wire [N_IN-1:0] in_outreg;
  generate for (gi = 0; gi < N_IN; gi++) begin : oreg
    wire [N_OUT-1:0] m;
    genvar o3;
    for (o3 = 0; o3 < N_OUT; o3++) begin : mm
      assign m[o3] = out_valid[o3] && f_src(out_flit[o3]) == gi;
    end
    assign in_outreg[gi] = |m;
  end endgenerate

  generate for (gi = 0; gi < N_IN; gi++) begin : inv_in
    wire [3:0] base = 4'(out_seq[gi] + in_outreg[gi]);   // seq of the flit at the head
    always @* if (rst_n) begin
      assert (p_route[gi] < N_OUT);
      assert (!p_v1[gi] || p_hv[gi]);
      assert (4'(in_seq[gi] - out_seq[gi]) == 4'(p_hv[gi] + p_v1[gi] + in_outreg[gi]));
      if (p_hv[gi]) assert (f_src(p_h[gi]) == gi && f_seq(p_h[gi]) == base);
      if (p_v1[gi]) assert (f_src(p_d1[gi]) == gi && f_seq(p_d1[gi]) == 4'(base + 1));
      if (p_hv[gi]) assert (f_sop(p_h[gi]) == !p_open[gi]);
      if (p_v1[gi]) assert (f_sop(p_d1[gi]) == f_eop(p_h[gi]));
      assert (in_open[gi] == (p_v1[gi] ? !f_eop(p_d1[gi]) :
                              p_hv[gi] ? !f_eop(p_h[gi]) : p_open[gi]));
      // a packet being sent is held by the output its route names
      if (p_open[gi]) assert (p_route[gi] < N_OUT && p_lk[p_route[gi]] && p_own[p_route[gi]] == gi);
    end
  end endgenerate

  generate for (go = 0; go < N_OUT; go++) begin : inv_out
    always @* if (rst_n) begin
      if (p_lk[go]) assert (p_own[go] < N_IN);
      assert (p_ptr[go] < N_IN);                       // registers only ever hold legal indices
      // locked to i: i is mid-packet here, or i's head is a SOP routed here
      if (p_lk[go]) assert (p_open[p_own[go]] ? p_route[p_own[go]] == go :
                            (p_hv[p_own[go]] && f_sop(p_h[p_own[go]]) && p_route[p_own[go]] == go));
      // the output register holds the flit most recently sent from the owner path
      if (out_valid[go]) assert (f_src(out_flit[go]) < N_IN);
      if (out_valid[go] && !f_eop(out_flit[go]))
        assert (p_lk[go] && p_own[go] == f_src(out_flit[go]) && p_open[f_src(out_flit[go])]);
      // observed packet state matches the switch
      if (out_open[go] && !out_valid[go])
        assert (p_lk[go] && p_own[go] == out_src[go] && p_open[out_src[go]]);
      if (out_valid[go] && !f_sop(out_flit[go])) assert (out_open[go]);
      if (out_valid[go] &&  f_sop(out_flit[go])) assert (!out_open[go]);
      if (out_valid[go] && out_open[go]) assert (f_src(out_flit[go]) == out_src[go]);
      if (!out_open[go] && !out_valid[go] && p_lk[go]) assert (!p_open[p_own[go]]);
      // credits: counter + buffered + in the output register + returning == CAP
      if (go != SINK_PORT)
        assert (8'(p_cnt[go]) + occ[go] + 8'(out_valid[go]) + 8'(credit_q[go]) == 8'(CAP));
    end
  end endgenerate
`endif
endmodule
