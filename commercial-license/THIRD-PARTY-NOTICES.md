# Third-party notices for commercial-license components

This file covers dependencies introduced by the `commercial-license/` component. It does not replace the repository root `LICENSE` or notices belonging to Dify.

## Bouncy Castle Cryptography for .NET

- Package: `BouncyCastle.Cryptography`
- Pinned version: `2.6.2`
- Project: https://www.bouncycastle.org/download/bouncy-castle-c/
- Package: https://www.nuget.org/packages/BouncyCastle.Cryptography/2.6.2
- License declared by the package: MIT

Used only for Ed25519 signing and verification primitives. Dify Commercial License does not implement Ed25519 itself.

## Microsoft .NET packages and container images

The Windows agent will use official Microsoft .NET packages for Windows Service hosting and DPAPI access. The gateway will use official Microsoft .NET SDK and ASP.NET Runtime container images. Exact image tags and package versions are pinned by project and deployment files; their upstream notices remain applicable.

Before a public release, generate and attach an SBOM from the locked dependency graph and built container image, then reconcile this notice against that SBOM.
