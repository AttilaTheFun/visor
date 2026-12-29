// //tools/e2e/container: the Sessions container booted for real on a
// throwaway data folder, checked, stopped and deleted (ContainerCheck).

import Foundation

SelfSigning.ensure()
let options = ContainerCheckOptions.parse(Array(CommandLine.arguments.dropFirst()))
if let folder = options.devices { exit(await ContainerCheck.runDevices(options, folder: folder)) }
// `--owner-token-stdin`: the owner's token, piped in, held in memory alone
// (never an argument, the environment or a file); a terminal is refused.
let ownerToken = options.ownerTokenFromStdin ? OwnerToken.read() : nil
exit(await ContainerCheck(options: options, ownerToken: ownerToken).run())
