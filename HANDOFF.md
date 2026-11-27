# Mac IIvi handoff

## Shared Macintosh OSD

- Objective: align the Mac IIvi menu and Apply behavior with the Macintosh core family.
- Verified baseline: clean `sweep-iivi` at `14b1695`. The SCSI targets use IDs 0 and 1, and the CD-ROM uses ID 3. The 640x480 scanout uses VGA timing. Handoff for the earlier Template and keyboard sweep is in [the workspace](../handoffs/mac-sweep.md).
- Changes: `MacIIvi.sv` puts the floppy before the disks, labels disks with their SCSI IDs, and puts PRAM clear and NMI in Advanced. The existing loader slots, formats, status encodings, and reset mask are preserved. A manual PRAM selection waits for reset and contributes to Changes pending. Eject cancels a queued selection, replacement cancels stale slot requests, and Clear PRAM acts on the selected image. The FPGA still loads startup images automatically and can restart after a late startup mount.
- Checks: a descriptor comparison against HEAD, `git diff --check`, Icarus top elaboration with undefined modules skipped, and a bounded simulation of the extracted PRAM state machine passed. The simulated cases covered boot and late mounts, live scaler options, Apply, eject, clear/save ordering, and replacement during SD wait and copy. Native ModelSim could not start because of DLL relocation. WSL Icarus ran successfully. FPGA timing and MiSTer behavior remain unverified.
- Next step: after an authorized build, open the Video, Audio, and Advanced pages on MiSTer, mount a floppy and SCSI/CD images, and test startup PRAM, manual PRAM Apply, and eject before Apply.
