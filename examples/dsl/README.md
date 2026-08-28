# Dify DSL examples

This directory contains sanitized Workflow/Chatflow examples exported with Dify's official `include_secret=false` path.

Rules for committed examples:

- no credentials, API keys, customer licenses, account data, conversations or knowledge-base content;
- no dependency on the original deployment's databases or vector stores;
- environment-specific endpoints and identifiers must be replaced with documented placeholders;
- every file must pass the repository secret and private-data scan before release.

These examples are optional imports. A clean commercial deployment starts without application or knowledge-base data.

## Example-specific setup

- `idmp-test.yml` requires the local `tdengine_idmp` model-provider plugin and its separately configured local credentials.
- `xiaomine-assistant.yml` references the `db_query`, `tongyi`, and local `tdengine_idmp` plugins. Install approved local packages before importing in offline mode.
- After importing `xiaomine-assistant.yml`, replace `__CONFIGURE_DB_HOST__`, `__CONFIGURE_DB_NAME__`, and `__CONFIGURE_DB_USERNAME__`, then enter the database password directly in Dify. No password is committed here.
- Its knowledge-retrieval node is retained as an example but has `dataset_ids: []`; select a locally created knowledge base if that branch is needed.
