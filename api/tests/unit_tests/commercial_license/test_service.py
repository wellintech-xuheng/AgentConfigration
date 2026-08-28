from collections.abc import Callable
from dataclasses import dataclass

import httpx
import pytest

from services.commercial_license_service import CommercialLicenseService


@dataclass
class _Response:
    status_code: int
    content: bytes = b""


class _Client:
    def __init__(self, response: _Response | Exception):
        self.response = response
        self.calls: list[tuple[str, dict[str, str], dict[str, str] | None, float]] = []

    def post(
        self,
        url: str,
        *,
        json: dict[str, str],
        headers: dict[str, str] | None = None,
        timeout: float,
    ) -> _Response:
        self.calls.append((url, json, headers, timeout))
        if isinstance(self.response, Exception):
            raise self.response
        return self.response


def _service(
    response: _Response | Exception,
    workspace_state_validator: Callable[[], bool] | None = None,
) -> tuple[CommercialLicenseService, _Client]:
    client = _Client(response)
    return (
        CommercialLicenseService(
            http_client=client,
            gateway_url="http://commercial-license-gateway:8080",
            timeout_ms=250,
            workspace_state_validator=workspace_state_validator or (lambda: True),
        ),
        client,
    )


def test_gateway_204_with_empty_body_allows_request() -> None:
    service, client = _service(_Response(204))

    assert service.is_request_allowed("POST", "/v1/chat-messages") is True
    assert client.calls == [
        (
            "http://commercial-license-gateway:8080/internal/authorize",
            {"kind": "http", "method": "POST", "path": "/v1/chat-messages"},
            {"X-Commercial-License-Internal": "1"},
            0.25,
        )
    ]


@pytest.mark.parametrize("status_code", [403, 423, 503])
def test_gateway_denial_or_unavailability_fails_closed(status_code: int) -> None:
    service, _ = _service(_Response(status_code))

    assert service.is_request_allowed("GET", "/console/api/apps") is False


def test_gateway_timeout_fails_closed() -> None:
    service, _ = _service(httpx.TimeoutException("TEST-ONLY timeout"))

    assert service.is_request_allowed("GET", "/api/messages") is False


@pytest.mark.parametrize(
    ("response"),
    [
        _Response(200, b"not-a-supported-response"),
        _Response(204, b"unexpected-body"),
    ],
)
def test_malformed_gateway_response_fails_closed(response: _Response) -> None:
    service, _ = _service(response)

    assert service.is_request_allowed("GET", "/openapi/v1/apps") is False


def test_task_check_uses_same_fail_closed_gateway_contract() -> None:
    service, client = _service(_Response(204))

    assert service.is_task_allowed("tasks.dataset_indexing_task") is True
    assert client.calls[0][1:3] == (
        {
            "kind": "celery",
            "task": "tasks.dataset_indexing_task",
        },
        {"X-Commercial-License-Internal": "1"},
    )


def test_incompatible_workspace_state_fails_closed_after_gateway_allows() -> None:
    service, _ = _service(_Response(204), workspace_state_validator=lambda: False)

    assert service.is_request_allowed("GET", "/console/api/apps") is False


def test_workspace_state_check_failure_fails_closed() -> None:
    def failure() -> bool:
        raise RuntimeError("TEST-ONLY workspace state unavailable")

    service, _ = _service(_Response(204), workspace_state_validator=failure)

    assert service.is_task_allowed("tasks.dataset_indexing_task") is False
