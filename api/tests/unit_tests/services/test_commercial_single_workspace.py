"""Failure-first contracts for the commercial single-workspace boundary.

These tests intentionally exercise ``TenantService`` rather than controller
routes: setup, registration, OAuth, and dashboard creation all eventually use
this service.  The database contract test prevents a count-before-insert gate,
which is inherently racy when two workspace creations run concurrently.
"""

from collections.abc import Callable
from pathlib import Path
from unittest.mock import patch

import pytest
from sqlalchemy import CheckConstraint, UniqueConstraint, event, func, select
from sqlalchemy.orm import Session

from configs import dify_config
from models.account import Tenant
from models.base import TypeBase
from services.account_service import TenantService
from services.commercial_license_service import is_commercial_workspace_state_valid


def _create_tenant(name: str, *, session: Session) -> Tenant:
    """Run the real persistence path while isolating unrelated side effects."""
    with (
        patch("services.account_service.FeatureService.is_workspace_creation_allowed", return_value=True),
        patch("services.account_service.TenantPluginAutoUpgradeCategory", []),
        patch("services.account_service.generate_key_pair", return_value="test-public-key"),
        patch("services.credit_pool_service.CreditPoolService.create_default_pool"),
    ):
        return TenantService.create_tenant(name, session=session)


def _tenant_count(session: Session) -> int:
    return session.scalar(select(func.count()).select_from(Tenant)) or 0


def _exception_name(callable_: Callable[[], object]) -> str | None:
    try:
        callable_()
    except Exception as error:  # noqa: BLE001 - the public error type is part of the assertion below
        return type(error).__name__
    return None


def _commercial_singleton_table():
    """Locate the model by its structural contract, without freezing a module name."""
    candidates = [
        table
        for table in TypeBase.metadata.tables.values()
        if {"singleton_key", "tenant_id"}.issubset(table.columns.keys())
    ]
    assert len(candidates) == 1, (
        "commercial mode requires exactly one mapped singleton binding table "
        "with singleton_key and tenant_id columns"
    )
    return candidates[0]


def test_commercial_license_flag_is_part_of_the_api_config() -> None:
    assert hasattr(dify_config, "COMMERCIAL_LICENSE_ENABLED")


def test_commercial_mode_allows_the_first_workspace(
    monkeypatch: pytest.MonkeyPatch, sqlite_session: Session
) -> None:
    monkeypatch.setattr(dify_config, "COMMERCIAL_LICENSE_ENABLED", True, raising=False)

    tenant = _create_tenant("First workspace", session=sqlite_session)

    assert sqlite_session.get(Tenant, tenant.id) is tenant
    assert _tenant_count(sqlite_session) == 1


def test_commercial_mode_rejects_a_second_workspace(
    monkeypatch: pytest.MonkeyPatch, sqlite_session: Session
) -> None:
    monkeypatch.setattr(dify_config, "COMMERCIAL_LICENSE_ENABLED", True, raising=False)
    _create_tenant("First workspace", session=sqlite_session)

    error_name = _exception_name(lambda: _create_tenant("Second workspace", session=sqlite_session))

    assert (error_name, _tenant_count(sqlite_session)) == ("CommercialWorkspaceLimitError", 1)


def test_commercial_mode_reports_preexisting_multi_workspace_state_without_deleting_data(
    monkeypatch: pytest.MonkeyPatch, sqlite_session: Session
) -> None:
    # Simulate an existing Community deployment before commercial mode is enabled.
    monkeypatch.setattr(dify_config, "COMMERCIAL_LICENSE_ENABLED", False, raising=False)
    first = _create_tenant("Existing one", session=sqlite_session)
    second = _create_tenant("Existing two", session=sqlite_session)
    existing_ids = {first.id, second.id}

    monkeypatch.setattr(dify_config, "COMMERCIAL_LICENSE_ENABLED", True, raising=False)
    error_name = _exception_name(lambda: _create_tenant("Must not be created", session=sqlite_session))
    persisted_ids = set(sqlite_session.scalars(select(Tenant.id)).all())

    assert (error_name, persisted_ids) == ("CommercialWorkspaceStateError", existing_ids)


def test_runtime_gate_rejects_preexisting_multi_workspace_state(
    monkeypatch: pytest.MonkeyPatch, sqlite_session: Session
) -> None:
    monkeypatch.setattr(dify_config, "COMMERCIAL_LICENSE_ENABLED", False, raising=False)
    _create_tenant("Existing one", session=sqlite_session)
    _create_tenant("Existing two", session=sqlite_session)

    assert is_commercial_workspace_state_valid(session=sqlite_session) is False


def test_runtime_gate_accepts_fresh_or_correctly_bound_single_workspace(
    monkeypatch: pytest.MonkeyPatch, sqlite_session: Session
) -> None:
    assert is_commercial_workspace_state_valid(session=sqlite_session) is True

    monkeypatch.setattr(dify_config, "COMMERCIAL_LICENSE_ENABLED", True, raising=False)
    _create_tenant("Bound workspace", session=sqlite_session)

    assert is_commercial_workspace_state_valid(session=sqlite_session) is True


def test_disabled_commercial_mode_preserves_multiple_workspace_behavior(
    monkeypatch: pytest.MonkeyPatch, sqlite_session: Session
) -> None:
    monkeypatch.setattr(dify_config, "COMMERCIAL_LICENSE_ENABLED", False, raising=False)

    _create_tenant("First workspace", session=sqlite_session)
    _create_tenant("Second workspace", session=sqlite_session)

    assert _tenant_count(sqlite_session) == 2


def test_commercial_gate_does_not_depend_on_counting_tenants(
    monkeypatch: pytest.MonkeyPatch, sqlite_session: Session
) -> None:
    monkeypatch.setattr(dify_config, "COMMERCIAL_LICENSE_ENABLED", True, raising=False)
    statements: list[str] = []

    def capture_statement(_conn: object, _cursor: object, statement: str, *_args: object) -> None:
        statements.append(" ".join(statement.lower().split()))

    event.listen(sqlite_session.bind, "before_cursor_execute", capture_statement)
    try:
        _create_tenant("First workspace", session=sqlite_session)
    finally:
        event.remove(sqlite_session.bind, "before_cursor_execute", capture_statement)

    tenant_count_queries = [
        statement
        for statement in statements
        if "count(" in statement and (" from tenants" in statement or " from \"tenants\"" in statement)
    ]
    assert tenant_count_queries == [], "the concurrency gate must be a database singleton insert, not COUNT(tenants)"


def test_commercial_workspace_binding_is_a_database_enforced_singleton() -> None:
    table = _commercial_singleton_table()
    singleton_key = table.c.singleton_key
    tenant_id = table.c.tenant_id

    assert singleton_key.primary_key and not singleton_key.nullable
    assert tenant_id.foreign_keys and {fk.target_fullname for fk in tenant_id.foreign_keys} == {"tenants.id"}
    assert not tenant_id.nullable

    tenant_is_unique = tenant_id.unique or any(
        isinstance(constraint, UniqueConstraint) and {column.name for column in constraint.columns} == {"tenant_id"}
        for constraint in table.constraints
    )
    assert tenant_is_unique

    checks = [str(constraint.sqltext).replace(" ", "").lower() for constraint in table.constraints if isinstance(constraint, CheckConstraint)]
    assert any("singleton_key=1" in check or "singleton_key==1" in check for check in checks), (
        "singleton_key must be constrained to the sole value 1"
    )


def test_commercial_workspace_singleton_has_an_alembic_migration() -> None:
    table = _commercial_singleton_table()
    migrations_dir = Path(__file__).parents[3] / "migrations" / "versions"
    migration_sources = "\n".join(path.read_text(encoding="utf-8") for path in migrations_dir.glob("*.py"))

    assert f'create_table("{table.name}"' in migration_sources or f"create_table('{table.name}'" in migration_sources, (
        f"mapped table {table.name!r} must be created by an Alembic migration"
    )
