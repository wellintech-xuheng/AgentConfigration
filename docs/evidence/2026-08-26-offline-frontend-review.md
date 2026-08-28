# Offline frontend review evidence

## Result

The independent frontend review found that the existing marketplace flag is insufficient. V1 will use a server-authoritative `network_access_mode` and derive centralized frontend capabilities from it.

Offline mode must cover both navigation and direct/deep routes for Marketplace, template marketplace, GitHub plugin installation, online plugin update, missing-plugin online installation prompts, external release/price/community/repository/documentation links, and marketplace template/plugin network services.

Installed plugins and local `.difypkg` upload remain available. `/marketplace` should redirect to the local plugin manager, and missing-plugin UI should present identifiers plus local-upload guidance. The offline CSP and automated checks must prove that no unapproved external request is emitted.

## Candidate source seams

- main navigation and `/marketplace` route;
- plugin install dropdown, hooks and plugin services;
- home templates header and marketplace template service;
- help, About, support, version and repository links;
- `web/proxy.ts` CSP policy.

## Mutation statement

The reviewer performed a read-only inventory and changed no repository files.
