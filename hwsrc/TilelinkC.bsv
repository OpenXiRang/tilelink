package TilelinkC;

import Vector::*;
import ConfigReg::*;
import TlCodec::*;

// TileLink Cached (TL-C) 5-channel coherence directory tracking N/B/T permission states.

interface TlcDirIfc#(numeric type lines, numeric type dw);
  method Action acquire(Bool valid, Bit#(TLog#(lines)) line, Bit#(3) aop, Bit#(3) param, Bit#(1) srcId);
  method Bool probeValid;
  method Bit#(1) probeTarget;
  method Action probeAck(Bit#(1) srcId, Bit#(3) param);
  method Bool grantValid;
  method Bit#(3) grantOp;
  method Bit#(2) grantParam;
  method Bit#(dw) grantData;
  method Action grantAck;
  method Action releaseLine(Bool valid, Bit#(TLog#(lines)) line, Bit#(1) srcId, Bit#(dw) wdata);
  method Bit#(2) lineState(Bit#(TLog#(lines)) line, Bit#(1) srcId);
endinterface

module mkTlcDirectory(TlcDirIfc#(lines, dw));
  Vector#(lines, Vector#(2, Reg#(Bit#(2)))) perms <- replicateM(replicateM(mkConfigReg(permN)));
  Vector#(lines, Reg#(Bit#(dw)))            mem   <- replicateM(mkConfigReg(0));

  Reg#(Bit#(2)) st   <- mkConfigReg(0); // 0=IDLE, 1=PROBE, 2=GRANT, 3=WAIT_E
  Reg#(Bit#(TLog#(lines))) curLine <- mkConfigReg(0);
  Reg#(Bit#(1))  curSrc   <- mkConfigReg(0);
  Reg#(Bit#(3))  curAop   <- mkConfigReg(6);
  Reg#(Bit#(3))  curParam <- mkConfigReg(0);

  method Action acquire(Bool valid, Bit#(TLog#(lines)) line, Bit#(3) aop, Bit#(3) param, Bit#(1) srcId);
    if (st == 0 && valid) begin
      curLine  <= line;
      curSrc   <= srcId;
      curAop   <= aop;
      curParam <= param;
      Bit#(1) other = ~srcId;
      if (perms[line][other] != permN)
        st <= 1;
      else
        st <= 2;
    end
  endmethod

  method Bool probeValid  = (st == 1);
  method Bit#(1) probeTarget = ~curSrc;

  method Action probeAck(Bit#(1) srcId, Bit#(3) param);
    if (st == 1 && srcId == ~curSrc) begin
      perms[curLine][srcId] <= tlcNextPerm(param, permN);
      st <= 2;
    end
  endmethod

  method Bool grantValid     = (st == 2);
  method Bit#(3) grantOp     = tlcGrantOp(curAop);
  method Bit#(2) grantParam  = tlcNextPerm(curParam, permN);
  method Bit#(dw) grantData  = mem[curLine];

  method Action grantAck;
    if (st == 2) begin
      perms[curLine][curSrc] <= tlcNextPerm(curParam, permN);
      st <= 0;
    end
  endmethod

  method Action releaseLine(Bool valid, Bit#(TLog#(lines)) line, Bit#(1) srcId, Bit#(dw) wdata);
    if (valid) begin
      if (perms[line][srcId] == permT)
        mem[line] <= wdata;
      perms[line][srcId] <= permN;
    end
  endmethod

  method Bit#(2) lineState(Bit#(TLog#(lines)) line, Bit#(1) srcId) = perms[line][srcId];
endmodule


// Parameterized N-master TileLink-C directory with ProbeAckData dirty writeback and snoop timeout.
interface TlcDirNIfc#(numeric type masters, numeric type lines, numeric type dw);
  method Action acquire(Bool valid, Bit#(TLog#(lines)) line, Bit#(3) aop, Bit#(3) param, Bit#(TLog#(masters)) srcId);
  (* always_ready *) method Bool                   probeValid;
  (* always_ready *) method Bit#(masters)          probeMask;
  method Action probeAck(Bit#(TLog#(masters)) srcId, Bit#(3) param, Bool hasData, Bit#(dw) wdata);
  (* always_ready *) method Bool                   grantValid;
  (* always_ready *) method Bit#(3)                grantOp;
  (* always_ready *) method Bit#(2)                grantParam;
  (* always_ready *) method Bit#(dw)               grantData;
  method Action grantAck;
  method Action releaseLine(Bool valid, Bit#(TLog#(lines)) line, Bit#(TLog#(masters)) srcId, Bool hasData, Bit#(dw) wdata);
  (* always_ready *) method Bit#(2)                lineState(Bit#(TLog#(lines)) line, Bit#(TLog#(masters)) srcId);
  (* always_ready *) method Bool                   snoopTimeout;
  (* always_ready *) method Bool                   swmrOk;
endinterface

module mkTlcDirN#(Integer maxProbeCycles)(TlcDirNIfc#(masters, lines, dw))
    provisos (Add#(1, _m, masters), Add#(1, _l, lines));
  Vector#(lines, Vector#(masters, Reg#(Bit#(2)))) perms <- replicateM(replicateM(mkConfigReg(permN)));
  Vector#(lines, Reg#(Bit#(dw)))                  mem   <- replicateM(mkConfigReg(0));

  Reg#(Bit#(2)) st <- mkConfigReg(0); // 0=IDLE, 1=PROBE, 2=GRANT
  Reg#(Bit#(TLog#(lines)))   curLine  <- mkConfigReg(0);
  Reg#(Bit#(TLog#(masters))) curSrc   <- mkConfigReg(0);
  Reg#(Bit#(3))              curAop   <- mkConfigReg(6);
  Reg#(Bit#(3))              curParam <- mkConfigReg(0);
  Reg#(Bit#(masters))        pendMask <- mkConfigReg(0);
  Reg#(Bit#(16))             wdogCnt  <- mkConfigReg(0);
  Reg#(Bool)                 wdogErr  <- mkConfigReg(False);
  PulseWire                  ackW     <- mkPulseWire;
  PulseWire                  acqW     <- mkPulseWire;

  rule tick_probe_wdog (st == 1 && !ackW && !acqW);
    if (wdogCnt >= fromInteger(maxProbeCycles)) begin
      wdogErr  <= True;
      pendMask <= 0;
      st       <= 2;
    end else begin
      wdogCnt <= wdogCnt + 1;
    end
  endrule

  method Action acquire(Bool valid, Bit#(TLog#(lines)) line, Bit#(3) aop, Bit#(3) param, Bit#(TLog#(masters)) srcId);
    if (st == 0 && valid) begin
      acqW.send;
      curLine  <= line;
      curSrc   <= srcId;
      curAop   <= aop;
      curParam <= param;
      wdogCnt  <= 0;
      wdogErr  <= False;
      Bit#(2) target = tlcNextPerm(param, permN);
      Bit#(masters) pm = 0;
      for (Integer i = 0; i < valueOf(masters); i = i + 1) begin
        if (fromInteger(i) != srcId && perms[line][i] != permN) begin
          if (target == permT || perms[line][i] == permT)
            pm[i] = 1'b1;
        end
      end
      pendMask <= pm;
      st <= (pm != 0) ? 1 : 2;
    end
  endmethod

  method Bool probeValid = (st == 1);
  method Bit#(masters) probeMask = pendMask;

  method Action probeAck(Bit#(TLog#(masters)) srcId, Bit#(3) param, Bool hasData, Bit#(dw) wdata);
    if (st == 1 && pendMask[srcId] == 1'b1) begin
      ackW.send;
      if (hasData && perms[curLine][srcId] == permT)
        mem[curLine] <= wdata;
      perms[curLine][srcId] <= tlcNextPerm(param, permN);
      Bit#(masters) nextPm = pendMask & ~(1 << srcId);
      pendMask <= nextPm;
      if (nextPm == 0) st <= 2;
    end
  endmethod

  method Bool grantValid = (st == 2);
  method Bit#(3) grantOp = tlcGrantOp(curAop);
  method Bit#(2) grantParam = tlcNextPerm(curParam, permN);
  method Bit#(dw) grantData = mem[curLine];

  method Action grantAck;
    if (st == 2) begin
      perms[curLine][curSrc] <= tlcNextPerm(curParam, permN);
      st <= 0;
    end
  endmethod

  method Action releaseLine(Bool valid, Bit#(TLog#(lines)) line, Bit#(TLog#(masters)) srcId, Bool hasData, Bit#(dw) wdata);
    if (valid) begin
      if (hasData && perms[line][srcId] == permT)
        mem[line] <= wdata;
      perms[line][srcId] <= permN;
    end
  endmethod

  method Bit#(2) lineState(Bit#(TLog#(lines)) line, Bit#(TLog#(masters)) srcId) = perms[line][srcId];
  method Bool snoopTimeout = wdogErr;

  method Bool swmrOk;
    Bool ok = True;
    for (Integer l = 0; l < valueOf(lines); l = l + 1) begin
      Integer tips = 0;
      Integer branches = 0;
      for (Integer m = 0; m < valueOf(masters); m = m + 1) begin
        if (perms[l][m] == permT) tips = tips + 1;
        else if (perms[l][m] == permB) branches = branches + 1;
      end
      if (tips > 1 || (tips == 1 && branches > 0)) ok = False;
    end
    return ok;
  endmethod
endmodule

endpackage
