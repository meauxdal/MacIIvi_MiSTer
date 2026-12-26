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
2. Press **F12** and mount a bootable partitioned SCSI image (`.hda`, `.img` or `.vhd`) in **HDD (SCSI ID 0)**, or mount a bootable floppy.
3. For floppy writes, set **Floppy write** to **On**. It defaults to **Off** and applies live once recording is idle. Read-only images stay protected. Eject from the Finder before swapping images so pending writes and DiskCopy checksums can be saved.

The IIvi and IIvx have reached Finder. The standalone Performa 600 has reached the System 7.1 installer and awaits a boot test with a known-good SCSI disk. The IIvx includes a 68882 and a 32 KiB motherboard cache. The cache awaits board testing.

The floppy drive accepts raw, DiskCopy 4.2 and MOOF images. Settings, mounted disks and PRAM are separate for each core. A starter [PRAM image](releases/MacIIvi.nvr) is included. CD and BlueSCSI Toolbox support for the renamed cores require a MiSTer Main build that recognizes those names.

## Development

Open the matching Quartus project above. Successful builds write their RBFs to `output_files/`. The [whole-core SDRAM bench](verilator/top_bench/build.sh) and [IIvx FPU tests](verilator/fpu_bench/run.sh) run under Verilator.

Forked from danifunker's Macintosh IIvi core. See the [license](LICENSE) and [hardware notes](docs/MacIIvi_HardwareConfig.md).
