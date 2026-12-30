// //tools/read_only_disk_trial: the Sessions container's read-only disks tried for real
// on bare metal (DiskTrial). Signs itself for the virtualization entitlement,
// then runs the trial on a throwaway --work folder and exits 0 when every
// check passed, 1 otherwise.
//
//   bazel run //tools/read_only_disk_trial --config=apple_cross_mac -- \
//     --work <throwaway folder outside Sessions/Sources and Visor's Containers> \
//     --linux <Visor's Linux programs folder> \
//     [--image <ghcr.io/attilathefun/visor-agent@sha256:…>] \
//     [--journaled <real-mke2fs image from Linux>] [--dirty <not-cleanly-unmounted image from Linux>]

import Foundation

SelfSigning.ensure()
let options = Options.parse(Array(CommandLine.arguments.dropFirst()))
exit(await DiskTrial(options: options).start())
