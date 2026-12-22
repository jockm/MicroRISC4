import 'dart:async';
import 'dart:io';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/memory_factory.dart';
import 'package:microrisc4_rohd/mr4_mesh_tile.dart';
import 'package:microrisc4_rohd/mr4_node256.dart';

void main() {
  group('Track M: 256-Core Node (2-Level Hierarchy + Hardware Boot Broadcast Wave)', () {
    test('Hardware Boot Broadcast Wave propagates in exact x+y cycles on 2x2 mesh', () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final uartRxd = Logic(name: 'uart_rxd');

      // Minimal program:
      //   Tile 0 (CPUID==0): write 0xB007 to NOC_BCAST_SEND (0x002B), then spin
      //   Workers (CPUID!=0): wait for NOC_STAT.b0, read NOC_RX_DATA (0x0022),
      //                       store to [0x0300], then spin
      // Hand-verify using node256_boot.hex if present, OR assemble inline via ROM words!
      final hexFile = File('../../build/asic_node256_asap7/node256_boot.hex');
      if (!hexFile.existsSync()) {
        final res = Process.runSync('python3', [
          '../../tools/mr4asm.py',
          '-I',
          '../../lib',
          '../../mr4src/asm/node256_boot.asm',
          '--hex',
          '-o',
          hexFile.path,
        ]);
        expect(res.exitCode, equals(0), reason: 'mr4asm failed: ${res.stderr}');
      }
      final romWords = MemoryFactory.loadBootRomFromHex(
        hexFile.path,
        baseAddr: 0x0100,
        wordCount: 512,
      );

      final tileCfg = CpuConfig(
        coreId: 0,
        enableCpuid: true,
        enableUart: true,
        enableCrossTraps: true,
        enableEpc: true,
        enableNoc: true,
        isPipelined: true,
        memReadLatency: 1,
        memoryTarget: MemoryTarget.asicFlop,
        bootRomBase: 0x0100,
        bootRomWords: romWords,
        clkFreqMhz: 100,
        trapTableBase: 0x0100,
        memWords: 1024,
      );

      final dut = Mr4MeshCluster(
        clk: clk,
        rstN: rstN,
        uartRxd: uartRxd,
        meshCols: 2,
        meshRows: 2,
        torus: false,
        pipelineRouter: false,
        enableBootWave: true,
        nocFifoDepth: 16,
        tileConfig: tileCfg,
        uartDivisor: 2,
        useTileBlackbox: false,
        name: 'test_bootwave_2x2',
      );
      await dut.build();

      rstN.put(0);
      uartRxd.put(1);

      final rxBytes = <int>[];
      var firstRootBcastCycle = -1;
      var firstCornerBcastCycle = -1;
      var cornerSeenWords = 0;

      // Sample UART TX (divisor = 4) and monitor Boot Wave propagation latency
      var uartState = 0; // 0 = idle, 1..8 = data bits, 9 = stop
      var uartTicks = 0;
      var uartByte = 0;

      unawaited(Simulator.run());
      try {
        for (var c = 0; c < 6; c++) {
          await clk.nextPosedge;
        }
        rstN.put(1);

        const maxCycles = 3500;
        var cycle = 0;
        var sawPass = false;

        while (cycle < maxCycles) {
          await clk.nextPosedge;
          cycle++;

          // Observe Tile (0,0) root broadcast wave output vs Tile (1,1) corner output!
          final rootV = dut.tiles[0].bwSOutValid.value.isValid &&
              dut.tiles[0].bwSOutValid.value.toBool();
          if (rootV && firstRootBcastCycle < 0) {
            firstRootBcastCycle = cycle;
          }
          final cornerV = dut.tiles[3].bwSOutValid.value.isValid &&
              dut.tiles[3].bwSOutValid.value.toBool();
          if (cornerV) {
            cornerSeenWords++;
            if (firstCornerBcastCycle < 0) {
              firstCornerBcastCycle = cycle;
            }
          }

          // Decode UART TX at divisor=2
          final txd =
              dut.output('uart_txd').value.isValid ? dut.output('uart_txd').value.toInt() : 1;
          if (uartState == 0) {
            if (txd == 0) {
              uartState = 1;
              uartTicks = 3; // sample middle of bit 0 (1.5 bit times)
              uartByte = 0;
            }
          } else {
            uartTicks--;
            if (uartTicks == 0) {
              if (uartState <= 8) {
                uartByte |= (txd << (uartState - 1));
                uartState++;
                uartTicks = 2;
              } else {
                rxBytes.add(uartByte);
                uartState = 0;
                final text = String.fromCharCodes(rxBytes);
                if (text.contains('NODE256 PASS')) {
                  sawPass = true;
                  break;
                }
              }
            }
          }
        }

        final uartText = String.fromCharCodes(rxBytes);
        expect(firstRootBcastCycle, greaterThan(0),
            reason: 'Core 0 never pulsed Hardware Boot Broadcast Wave');
        expect(firstCornerBcastCycle - firstRootBcastCycle, equals(2),
            reason:
                'Corner (1,1) must receive Boot Wave in exact x+y = 1+1 = 2 cycles '
                '(root=$firstRootBcastCycle, corner=$firstCornerBcastCycle)');
        expect(cornerSeenWords, equals(4),
            reason: 'Corner (1,1) must see all 4 broadcast words with zero duplicates');
        expect(uartText, contains('MR4 NODE256 OK'));
        expect(sawPass, isTrue,
            reason: 'Expected NODE256 PASS across all 3 workers; UART was: "$uartText"');
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('2-level 256-core hierarchy SV emission (mr4_mesh_tile_256 -> mr4_supertile_4x4 -> mr4_node256_top)', () async {
      final tileCfg = CpuConfig(
        coreId: 0,
        enableCpuid: true,
        enableUart: true,
        enableCrossTraps: true,
        enableEpc: true,
        enableNoc: true,
        isPipelined: true,
        memReadLatency: 2,
        memoryTarget: MemoryTarget.asicSram1p,
        sramPdk: SramPdk.fakeram7,
        clkFreqMhz: 2500,
        trapTableBase: 0x0100,
        memWords: 2048,
      );

      final tile = Mr4MeshTile(
        clk: Logic(name: 'clk'),
        rstN: Logic(name: 'rst_n'),
        tileId: Logic(name: 'tile_id', width: 8),
        uartRxd: Logic(name: 'uart_rxd'),
        nInValid: Logic(name: 'n_in_valid'),
        nInType: Logic(name: 'n_in_type'),
        nInSrc: Logic(name: 'n_in_src', width: 8),
        nInDst: Logic(name: 'n_in_dst', width: 8),
        nInPayload: Logic(name: 'n_in_payload', width: 16),
        nOutReady: Logic(name: 'n_out_ready'),
        sInValid: Logic(name: 's_in_valid'),
        sInType: Logic(name: 's_in_type'),
        sInSrc: Logic(name: 's_in_src', width: 8),
        sInDst: Logic(name: 's_in_dst', width: 8),
        sInPayload: Logic(name: 's_in_payload', width: 16),
        sOutReady: Logic(name: 's_out_ready'),
        eInValid: Logic(name: 'e_in_valid'),
        eInType: Logic(name: 'e_in_type'),
        eInSrc: Logic(name: 'e_in_src', width: 8),
        eInDst: Logic(name: 'e_in_dst', width: 8),
        eInPayload: Logic(name: 'e_in_payload', width: 16),
        eOutReady: Logic(name: 'e_out_ready'),
        wInValid: Logic(name: 'w_in_valid'),
        wInType: Logic(name: 'w_in_type'),
        wInSrc: Logic(name: 'w_in_src', width: 8),
        wInDst: Logic(name: 'w_in_dst', width: 8),
        wInPayload: Logic(name: 'w_in_payload', width: 16),
        wOutReady: Logic(name: 'w_out_ready'),
        bwWInValid: Logic(name: 'bw_w_in_valid'),
        bwWInData: Logic(name: 'bw_w_in_data', width: 16),
        bwNInValid: Logic(name: 'bw_n_in_valid'),
        bwNInData: Logic(name: 'bw_n_in_data', width: 16),
        meshCols: 16,
        meshRows: 16,
        pipelineRouter: true,
        enableBootWave: true,
        tileModuleName: 'mr4_mesh_tile_256',
        config: tileCfg,
        name: 'mr4_mesh_tile_256',
      );
      await tile.build();
      final tileSv = tile.dumpSystemVerilog();
      expect(tileSv, contains('module mr4_mesh_tile_256'));
      expect(tileSv, contains('bw_e_out_valid'));
      expect(tileSv, contains('bw_s_out_data'));
      expect(tileSv, isNot(contains('EHXPLLL')));
      expect(tileSv, isNot(contains('ram_style')));

      final st = Mr4Supertile4x4(
        clk: Logic(name: 'clk'),
        rstN: Logic(name: 'rst_n'),
        supertileX: Logic(name: 'supertile_x', width: 2),
        supertileY: Logic(name: 'supertile_y', width: 2),
        uartRxd: Logic(name: 'uart_rxd'),
        nInValid: List.generate(4, (k) => Logic(name: 'n${k}_in_valid')),
        nInType: List.generate(4, (k) => Logic(name: 'n${k}_in_type')),
        nInSrc: List.generate(4, (k) => Logic(name: 'n${k}_in_src', width: 8)),
        nInDst: List.generate(4, (k) => Logic(name: 'n${k}_in_dst', width: 8)),
        nInPayload: List.generate(4, (k) => Logic(name: 'n${k}_in_payload', width: 16)),
        nOutReady: List.generate(4, (k) => Logic(name: 'n${k}_out_ready')),
        sInValid: List.generate(4, (k) => Logic(name: 's${k}_in_valid')),
        sInType: List.generate(4, (k) => Logic(name: 's${k}_in_type')),
        sInSrc: List.generate(4, (k) => Logic(name: 's${k}_in_src', width: 8)),
        sInDst: List.generate(4, (k) => Logic(name: 's${k}_in_dst', width: 8)),
        sInPayload: List.generate(4, (k) => Logic(name: 's${k}_in_payload', width: 16)),
        sOutReady: List.generate(4, (k) => Logic(name: 's${k}_out_ready')),
        eInValid: List.generate(4, (k) => Logic(name: 'e${k}_in_valid')),
        eInType: List.generate(4, (k) => Logic(name: 'e${k}_in_type')),
        eInSrc: List.generate(4, (k) => Logic(name: 'e${k}_in_src', width: 8)),
        eInDst: List.generate(4, (k) => Logic(name: 'e${k}_in_dst', width: 8)),
        eInPayload: List.generate(4, (k) => Logic(name: 'e${k}_in_payload', width: 16)),
        eOutReady: List.generate(4, (k) => Logic(name: 'e${k}_out_ready')),
        wInValid: List.generate(4, (k) => Logic(name: 'w${k}_in_valid')),
        wInType: List.generate(4, (k) => Logic(name: 'w${k}_in_type')),
        wInSrc: List.generate(4, (k) => Logic(name: 'w${k}_in_src', width: 8)),
        wInDst: List.generate(4, (k) => Logic(name: 'w${k}_in_dst', width: 8)),
        wInPayload: List.generate(4, (k) => Logic(name: 'w${k}_in_payload', width: 16)),
        wOutReady: List.generate(4, (k) => Logic(name: 'w${k}_out_ready')),
        bwNInValid: List.generate(4, (k) => Logic(name: 'bw_n${k}_in_valid')),
        bwNInData: List.generate(4, (k) => Logic(name: 'bw_n${k}_in_data', width: 16)),
        bwWInValid: List.generate(4, (k) => Logic(name: 'bw_w${k}_in_valid')),
        bwWInData: List.generate(4, (k) => Logic(name: 'bw_w${k}_in_data', width: 16)),
        useTileBlackbox: true,
      );
      await st.build();
      final stSv = st.dumpSystemVerilog();
      expect(stSv, contains('module mr4_supertile_4x4'));
      expect(stSv, contains('`ifndef MR4_HIER_SIM'));
      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          expect(stSv, contains('u_tile_${x}_$y'));
        }
      }

      final top = Mr4Node256(
        clk: Logic(name: 'clk'),
        rstN: Logic(name: 'rst_n'),
        uartRxd: Logic(name: 'uart_rxd'),
        torus: false,
      );
      await top.build();
      final topSv = top.dumpSystemVerilog();
      expect(topSv, contains('module mr4_node256_top'));
      expect(topSv, contains('`ifndef MR4_HIER_SIM'));
      for (var sy = 0; sy < 4; sy++) {
        for (var sx = 0; sx < 4; sx++) {
          expect(topSv, contains('u_st_${sx}_$sy'));
        }
      }
      expect(topSv, isNot(contains('EHXPLLL')));
    });
  });
}
