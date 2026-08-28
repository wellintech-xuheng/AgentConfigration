# Sanitized DSL export evidence

## Source inventory

The running Dify 1.16.1 PostgreSQL instance was queried read-only and contained two `advanced-chat` applications selected for example export:

- `小Mine助手`
- `idmp测试`

The existing database, applications, knowledge bases and Docker volumes were not modified.

## Export path

Both applications were exported through the running API image's official `AppDslService.export_dsl(..., include_secret=False)` implementation. The generated files were copied to `examples/dsl/` and then inspected for deployment-specific and sensitive values.

The official export removed Dify credential objects but did not remove manually entered tool parameters. Sanitization therefore additionally:

- replaced the image-backed application icon with an emoji;
- removed plugin icon URLs containing the source host and tenant ID;
- replaced database host, name and username with explicit configuration placeholders;
- blanked both database password values;
- normalized the example database port to 3306;
- removed the encrypted source knowledge-base binding by setting `dataset_ids: []`.

## Verification

- Strict UTF-8 decoding passed for both YAML files and their README.
- Focused scans found no original host address, tenant URL, database password value or encrypted dataset binding.
- The running Dify API image parsed both sanitized YAML files successfully.
- Parsed graph counts: `小Mine助手` 17 nodes / 16 edges; `idmp测试` 3 nodes / 2 edges.

## Remaining release work

The files still require an import test against an isolated clean commercial deployment and the repository-wide secret/history/image-layer scan before release. Required plugins must be supplied or documented for local offline installation.
