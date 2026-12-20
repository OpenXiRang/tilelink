package TlcDirNTb;
import TilelinkC::*;
(* synthesize *)
module mkTlcDirNTb(Empty);
  TlcDirNIfc#(4, 8, 64) dir <- mkTlcDirN(8);
  Reg#(Bit#(4)) ph <- mkReg(0);
  rule step;
    if (!dir.swmrOk) begin $display("FAIL SWMR"); $finish(1); end
    case (ph)
      0: action dir.acquire(True, 0, 6, 0, 0); ph <= 1; endaction // m0 AcqT (param=0 -> permT)
      1: action if (!dir.grantValid) begin $display("FAIL ph1"); $finish(1); end dir.grantAck; ph <= 2; endaction
      2: action dir.acquire(True, 0, 6, 0, 1); ph <= 3; endaction // m1 AcqT -> probes m0
      3: action if (!dir.probeValid || dir.probeMask != 4'b0001) begin $display("FAIL ph3 v=%b m=%b", dir.probeValid, dir.probeMask); $finish(1); end dir.probeAck(0, 2, True, 64'hCAFE_BABE_1234_5678); ph <= 4; endaction // param=2 -> permN + dirty data
      4: action if (!dir.grantValid || dir.grantData != 64'hCAFE_BABE_1234_5678) begin $display("FAIL ph4 v=%b d=%h", dir.grantValid, dir.grantData); $finish(1); end dir.grantAck; ph <= 5; endaction
      default: action $display("PASS TlcDirNTb: 4-master ProbeAckData dirty writeback & SWMR"); $finish(0); endaction
    endcase
  endrule
endmodule
endpackage
