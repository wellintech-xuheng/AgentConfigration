# ADR: unified .NET 8 commercial-license implementation

## Status

Accepted for the Windows + Docker Desktop V1 implementation.

## Context

The approved architecture separates a Windows host authority from a Docker license gateway. The current build host has .NET SDK 8.0.414 and no Go toolchain. Maintaining separate Go and .NET implementations would duplicate the license schema, canonicalization, signature and policy state machine.

## Decision

- `CommercialLicense.Core` targets `net8.0` and owns strict schemas, canonicalization, Ed25519 verification, machine-code derivation, time/grace policy and signed lease contracts.
- `CommercialLicense.Gateway` is ASP.NET Core `net8.0`, published as a Linux container. It exposes the recovery portal and internal authorization API but does not become a custom streaming reverse proxy.
- `CommercialLicense.WindowsAgent` targets Windows on .NET 8, runs as a Windows Service, owns hardware identity, DPAPI LocalMachine protected state, device attestation and atomic license installation.
- Projects use nullable reference types, implicit usings, deterministic builds, analyzers and warnings-as-errors for commercial-license source.
- Ed25519 uses the official `BouncyCastle.Cryptography` package with an exact pinned version, locked restore and a recorded third-party notice. Production issuer private material is never accepted as a repository input.
- A license envelope is a strict JSON object containing only `key_id`, `payload`, and `signature`. `payload` is unpadded Base64URL of the canonical UTF-8 payload bytes; `signature` is exactly 64 bytes after strict Base64URL decoding.
- Canonicalization is implemented for the frozen license contract using RFC 8785 ordering and JSON encoding. The token-level parser rejects unknown or duplicate fields, comments, trailing commas, floating-point numbers, non-canonical Base64URL, invalid UTF-8, invalid surrogates and unsupported extensions. Decoded payload bytes must equal the canonical reserialization byte-for-byte before signature verification.
- Production issuer public keys are an embedded `key_id` allowlist. Environment variables, mounted configuration and uploaded files cannot add or replace trust anchors.
- The Windows agent and Linux gateway use mutual TLS. The agent signs a domain-separated attestation payload containing the protocol version, purpose, audience, at least 256 bits of nonce, caller identity, license digest, machine code, device public key, issue time and expiry. Nonces are single-use with a short TTL and replay cache.
- Issuer and device keys have separate roles: the issuer signs licenses; the DPAPI-protected device key signs host attestations. The gateway owns neither private key and forwards the agent-signed short attestation to API/worker consumers.

## Consequences

- The gateway container must be built and tested for Linux even though development occurs on Windows.
- The Windows agent can use platform DPAPI without exposing that platform dependency to the gateway or shared core.
- Sharing the contract reduces protocol drift, but the gateway must still verify host-agent challenges and signed leases independently instead of trusting an unauthenticated status response.
- Adding any signed payload field requires a schema/version change and new canonical test vectors.
- The gateway requires installer-provisioned client credentials mounted as Docker secrets; no generated certificate or pairing secret is committed.

## Rejected alternatives

- Reusing Dify Enterprise licensing: it would enable unrelated enterprise behavior and cannot represent the required states.
- Substituting ECDSA for Ed25519: it would change the approved license format and machine-attestation design.
- A custom gateway reverse proxy: it would unnecessarily risk Dify SSE, WebSocket and file streaming behavior; nginx remains the data-plane proxy.
