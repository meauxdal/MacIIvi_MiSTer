# Macintosh IIvi, IIvx and Performa 600 for MiSTer

## Required ROMs (BIOS)

All three cores use the same ROM files. Copy all three into the matching folder under `/media/fat/games/` and reload the core.

| File | Size | Contents |
|---|---:|---|
| [boot0.rom](releases/boot0.rom) | 1,048,576 bytes | System ROM for all three models. Apple checksum `4957EB49`, CRC32 `61BE06E5`. |
| [boot1.rom](releases/boot1.rom) | 32,768 bytes | Macintosh Display Card 8•24 declaration ROM, Apple part 341-0868, CRC32 `57F925FA`. |
| [boot2.rom](releases/boot2.rom) | 4,352 bytes | Egret firmware, Apple part 341S0851, CRC32 `EA9EA6E4`. |

| Core | Games folder | Quartus project |
|---|---|---|
| Macintosh IIvi | `MacIIvi` | [MacIIvi.qpf](MacIIvi.qpf) |
| Macintosh IIvx | `MacIIvx` | [MacIIvx.qpf](MacIIvx.qpf) |
| Macintosh Performa 600 | `MacPerforma600` | [MacPerforma600.qpf](MacPerforma600.qpf) |

## Boot and test

1. Copy the matching RBF to your MiSTer SD card and launch it.
2. Press **F12** and mount a bootable partitioned SCSI image (`.hda`, `.img` or `.vhd`) in **HDD 0**, or mount a bootable floppy.
3. For floppy writes, set **Floppy write** to **On**. It defaults to **Off** and applies live once recording is idle. Read-only images stay protected. Eject from the Finder before swapping images so pending writes and DiskCopy checksums can be saved.

The IIvi and IIvx have reached Finder. The standalone Performa 600 has reached the System 7.1 installer and awaits a boot test with a known-good SCSI disk. The IIvx includes a 68882 and a 32 KiB motherboard cache. The cache awaits board testing.

**HDD 0** and **HDD 1** use SCSI IDs 0 and 1. **CD** uses SCSI ID 3. Select a settings image under **Advanced > PRAM**, then choose **Apply and reset**.

**Input > Mouse speed** takes effect immediately. Choose **Normal** for full speed or **/2**, **/4** or **/8** to slow the pointer.

The floppy drive accepts raw, DiskCopy 4.2 and MOOF images. Settings, mounted disks and PRAM are separate for each core. A starter [PRAM image](releases/MacIIvi.nvr) is included. CD and BlueSCSI Toolbox support for the renamed cores require a MiSTer Main build that recognizes those names.

## Development

Open the matching Quartus project above. Successful builds write their RBFs to `output_files/`. The [whole-core SDRAM bench](verilator/top_bench/build.sh) and [IIvx FPU tests](verilator/fpu_bench/run.sh) run under Verilator.

### Experimental model switch

[MacIIvi_Models.qpf](MacIIvi_Models.qpf) puts the IIvi and Performa 600 in one core, `MacIIvi`, with a **Model** option that takes effect on **Apply and reset**. It changes the machine ID, CPU clock and bus interface together. It has run only in simulation. The separate projects remain the references for speed and timing.

### Experimental Apple 8*24

[IIvi JMFB](MacIIvi_JMFB.qpf) and [IIvx JMFB](MacIIvx_JMFB.qpf) use [Bender's IIfx card and DDR3 arbiter](https://github.com/bender65816/MacIIfx_MiSTer/tree/2cb13113496f897ad7be5c3d219c38719ce0be02) ([GPL-3.0-or-later](rtl/cpu/mc68030/LICENSE)). They use the same three ROM files and monitor settings as the standard projects. Millions is experimental at 640x480 and 512x384. The standard projects retain SDRAM video.

The shared RTL in [jmfb](rtl/nubus/jmfb/) uses the IIfx monitor and DDR3 constants. An empty `DECLROM_HEX` selects external ROM loading. The [IIvi adapter](rtl/nubus/iivi_jmfb.sv) handles slot E, split 16-bit transfers and the upper 16 KiB of `boot1.rom`. It drives the card's 40/80 MHz ports at 32.5/65 MHz with the same 1:2 phase relationship. Video runs at 100 MHz. Run `bash verilator/vram_bench/run_jmfb.sh` from the repository root to test the adapter and card.

Forked from danifunker's Macintosh IIvi core. See the [license](LICENSE) and [hardware notes](docs/MacIIvi_HardwareConfig.md).
