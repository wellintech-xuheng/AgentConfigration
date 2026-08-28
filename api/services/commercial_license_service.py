"""Fail-closed client for the local commercial-license Gateway."""

from collections.abc import Callable
from typing import Protocol

import httpx
from sqlalchemy import select
from sqlalchemy.orm import Session

from configs import dify_config
from models.account import CommercialWorkspaceBinding, Tenant

_INTERNAL_AUTHORIZATION_HEADERS = {"X-Commercial-License-Internal": "1"}


class _HttpResponse(Protocol):
    status_code: int
    content: bytes


class _HttpClient(Protocol):
    def post(
        self,
        url: str,
        *,
        json: dict[str, str],
        headers: dict[str, str],
        timeout: float,
    ) -> _HttpResponse: ...


def is_commercial_workspace_state_valid(*, session: Session) -> bool:
    """Accept only a fresh database or exactly one correctly bound workspace."""
    tenant_ids = list(session.scalars(select(Tenant.id).limit(2)).all())
    binding = session.get(CommercialWorkspaceBinding, 1)
    if not tenant_ids:
        return binding is None
    return len(tenant_ids) == 1 and binding is not None and binding.tenant_id == tenant_ids[0]


def _configured_workspace_state_validator() -> bool:
    # Imported lazily so module construction remains independent of Flask app
    # initialization; calls occur only inside a request or Celery app context.
    from extensions.ext_database import db

    return is_commercial_workspace_state_valid(session=db.session)


class CommercialLicenseTaskBlockedError(RuntimeError):
    """Raised before a worker enters business code while the installation is locked."""


class CommercialLicenseService:
    """Authorize API and worker operations through the internal Gateway.

    The contract deliberately recognizes exactly one success representation:
    HTTP 204 with an empty response body. Every transport or protocol deviation
    is a denial so a failed local licensing component cannot silently unlock Dify.
    """

    def __init__(
        self,
        http_client: _HttpClient,
        gateway_url: str,
        timeout_ms: int,
        workspace_state_validator: Callable[[], bool],
    ):
        self._http_client = http_client
        self._authorize_url = f"{gateway_url.rstrip('/')}/internal/authorize"
        self._timeout_seconds = timeout_ms / 1000
        self._workspace_state_validator = workspace_state_validator

    @classmethod
    def from_config(cls) -> "CommercialLicenseService":
        return cls(
            http_client=httpx.Client(follow_redirects=False),
            gateway_url=dify_config.COMMERCIAL_LICENSE_GATEWAY_URL,
            timeout_ms=dify_config.COMMERCIAL_LICENSE_REQUEST_TIMEOUT_MS,
            workspace_state_validator=_configured_workspace_state_validator,
        )

    def _authorize(self, payload: dict[str, str]) -> bool:
        try:
            response = self._http_client.post(
                self._authorize_url,
                json=payload,
                headers=_INTERNAL_AUTHORIZATION_HEADERS,
                timeout=self._timeout_seconds,
            )
            if response.status_code != 204 or response.content != b"":
                return False
            return self._workspace_state_validator() is True
        except Exception:
            return False

    def is_request_allowed(self, method: str, path: str) -> bool:
        return self._authorize({"kind": "http", "method": method, "path": path})

    def is_task_allowed(self, task_name: str) -> bool:
        return self._authorize({"kind": "celery", "task": task_name})
