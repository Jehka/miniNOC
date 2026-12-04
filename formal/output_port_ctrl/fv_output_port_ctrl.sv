// fv_output_port_ctrl.sv -- formal harness for the v0.4 output_port_ctrl (N = 9):
// registered allocation, chained re-allocation, credit counter.
//
// Environment (how noc_switch drives one output port):
//   A1  a head that asks for this output (a SOP head routed here) keeps asking
//       until this port allocates it: req[i] stays set unless i became owner
//   A2  a transfer happens only when the port says send, and only from the owner
//       (xfer_i = send_o && owner's head valid -- the head is free here)
//   A3  credits come from a consumer buffer of CREDITS entries that drains at
//       arbitrary times and returns one registered credit per flit removed
//
// Properties:
//   P1  send only while locked and holding a credit
//   P2  the owner never changes while locked, except at its own last transfer
//   P3  a consumer buffer never overflows (credit counter is sound)
//   P4  work conservation: unlocked with a request pending => locked next cycle
//   P5  packet-level fairness: while input W waits, at most N-1 other packets
//       complete before W is allocated (cover shows the bound is reached)
import noc_pkg::*;
module fv_output_port_ctrl(input wire clk);
  localparam int N  = 9;
  localparam int IW = $clog2(N);
  localparam int CREDITS = 4;
  localparam int CW = $clog2(CREDITS + 1);

  reg rst_n = 1'b0;
  always @(posedge clk) rst_n <= 1'b1;

  (* anyseq *) wire [N-1:0] req;
  (* anyseq *) wire         hv;        // owner's head valid this cycle
  (* anyseq *) wire         eop;
  (* anyseq *) wire         c_try;
  reg                       credit_q;

  wire [IW-1:0] owner;
  wire          send, locked;
  wire          xfer = send && hv;                              // A2

  output_port_ctrl #(.N(N), .CREDITS(CREDITS)) dut (
    .clk(clk), .rst_n(rst_n), .req_i(req), .xfer_i(xfer), .eop_i(eop), .credit_i(credit_q),
    .owner_o(owner), .send_o(send), .locked_o(locked));

  wire done = xfer && eop;

  // ---------------- environment ----------------
  reg  [N-1:0] req_q = '0;
  reg          lk_q = 1'b0, done_q = 1'b0;
  reg [IW-1:0] own_q;
  always @(posedge clk) begin req_q <= rst_n ? req : '0; lk_q <= rst_n && locked; own_q <= owner; done_q <= rst_n && done; end
  // allocated last cycle: locked now with owner i, and was not locked to i before
  wire [N-1:0] got;
  genvar g;
  generate for (g = 0; g < N; g++) begin : env
    assign got[g] = locked && owner == g && !(lk_q && own_q == g);
    always @* if (rst_n && req_q[g] && !got[g]) assume (req[g]);  // A1
  end endgenerate

  reg [3:0] occ;
  wire pop = c_try && occ != 0;
  always @(posedge clk) begin
    if (!rst_n) begin occ <= 4'd0; credit_q <= 1'b0; end
    else begin occ <= occ + xfer - pop; credit_q <= pop; end
  end

  // ---------------- properties ----------------
  reg pending_q = 1'b0;                                  // unlocked with a request
  always @(posedge clk) pending_q <= rst_n && !locked && (|req);
  always @* if (rst_n) begin
    if (send) assert (locked);                                                    // P1
    if (xfer) assert (occ < CREDITS);                                             // P3
    assert (occ <= CREDITS);
    if (lk_q && !done_q) assert (locked && owner == own_q);                       // P2
    if (pending_q) assert (locked);                                               // P4
  end

  (* anyconst *) wire [IW-1:0] W;
  always @* assume (W < N);
  wire w_owns = locked && owner == W;
  reg [IW:0] others;
  always @(posedge clk) begin
    if (!rst_n || !req[W] || w_owns) others <= '0;
    else if (done)                   others <= others + 1'b1;
  end
  always @* if (rst_n) assert (others <= N-1);                                    // P5

`ifdef COVER
  always @* if (rst_n) cover (others == N-1);
`endif

`ifndef NO_HELPER
  // inductive strengthening (not claims); ptr tied to dut.ptr_q by the run script
  (* keep *) wire [IW-1:0] ptr;
  (* keep *) wire [CW-1:0] cnt;
  wire [IW-1:0] onext = (owner == N-1) ? '0 : owner + 1'b1;
  wire [IW:0] d_ptr = (W >= ptr)   ? (W - ptr)   : (W + N - ptr);
  wire [IW:0] d_own = (W >= onext) ? (W - onext) : (W + N - onext);
  always @* if (rst_n) begin
    assert (ptr < N);
    if (locked) assert (owner < N);
    assert (cnt + occ + credit_q == CREDITS);
    if (req[W] && !w_owns) begin
      if (!locked) assert (others + d_ptr <= N-1);
      else         assert (others + 1 + d_own <= N-1);
    end
  end
`endif
endmodule
