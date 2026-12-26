### Added

- **boot-container**: You can build the three-container boot image, sign it with throwaway test keys or through an external signer, and check the signatures on the host; no container has been signed for a real device. ([#376](https://github.com/automate-the-things/trusted-imx95/issues/376))
- **boot-container**: `make platform-image` publishes the OEI together with its memory training firmware, and the boot image takes no other OEI from a build; no platform build has been run with this change yet. ([#376](https://github.com/automate-the-things/trusted-imx95/issues/376))
