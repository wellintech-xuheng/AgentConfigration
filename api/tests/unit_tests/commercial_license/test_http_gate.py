from unittest.mock import Mock, patch

import pytest
from flask import Flask, has_app_context

from app_factory import CommercialLicenseSocketIOGate, create_flask_app_with_configs


PROTECTED_PATHS = [
    "/console/api/apps",
    "/api/messages",
    "/v1/chat-messages",
    "/openapi/v1/apps",
    "/files/upload",
    "/mcp/server/test/mcp",
    "/triggers/webhook/test",
    "/inner/api/workspaces",
]


@pytest.fixture
def commercial_app() -> Flask:
    app = create_flask_app_with_configs()
    for index, path in enumerate(PROTECTED_PATHS):
        app.add_url_rule(path, f"commercial_probe_{index}", lambda: {"ok": True}, methods=["GET", "POST"])
    app.add_url_rule("/health", "commercial_health", lambda: {"status": "ok"})
    return app


@pytest.mark.parametrize("path", PROTECTED_PATHS)
def test_disabled_commercial_gate_does_not_change_community_behavior(commercial_app: Flask, path: str) -> None:
    check = Mock(side_effect=AssertionError("disabled commercial gate must not contact Gateway"))
    with (
        patch("app_factory.dify_config.COMMERCIAL_LICENSE_ENABLED", False),
        patch("app_factory.CommercialLicenseService.is_request_allowed", check),
    ):
        response = commercial_app.test_client().get(path)

    assert response.status_code == 200
    check.assert_not_called()


@pytest.mark.parametrize("path", PROTECTED_PATHS)
def test_enabled_commercial_gate_allows_when_gateway_returns_204(commercial_app: Flask, path: str) -> None:
    with (
        patch("app_factory.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("app_factory.CommercialLicenseService.is_request_allowed", return_value=True) as check,
    ):
        response = commercial_app.test_client().get(path)

    assert response.status_code == 200
    check.assert_called_once_with("GET", path)


@pytest.mark.parametrize("path", PROTECTED_PATHS)
def test_enabled_commercial_gate_fails_closed_on_denial(commercial_app: Flask, path: str) -> None:
    with (
        patch("app_factory.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("app_factory.CommercialLicenseService.is_request_allowed", return_value=False),
    ):
        response = commercial_app.test_client().get(path)

    assert response.status_code == 423
    assert response.get_json()["message"] == "commercial_license_required"


@pytest.mark.parametrize("failure", [RuntimeError("malformed"), TimeoutError("timeout")])
def test_enabled_commercial_gate_fails_closed_when_service_raises(commercial_app: Flask, failure: Exception) -> None:
    with (
        patch("app_factory.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("app_factory.CommercialLicenseService.is_request_allowed", side_effect=failure),
    ):
        response = commercial_app.test_client().get("/v1/chat-messages")

    assert response.status_code == 423


def test_health_remains_available_while_commercial_gate_is_locked(commercial_app: Flask) -> None:
    with (
        patch("app_factory.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("app_factory.CommercialLicenseService.is_request_allowed", return_value=False) as check,
    ):
        response = commercial_app.test_client().get("/health")

    assert response.status_code == 200
    check.assert_not_called()


def test_socketio_gate_fails_closed_before_calling_socket_server(commercial_app: Flask) -> None:
    downstream = Mock(return_value=[b"connected"])
    start_response = Mock()
    gate = CommercialLicenseSocketIOGate(downstream, commercial_app)

    with (
        patch("app_factory.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("app_factory.CommercialLicenseService.is_request_allowed", return_value=False) as check,
    ):
        response = gate({"PATH_INFO": "/socket.io/", "REQUEST_METHOD": "GET"}, start_response)

    assert b"".join(response) == b'{"message":"commercial_license_required"}'
    start_response.assert_called_once()
    assert start_response.call_args.args[0] == "423 Locked"
    check.assert_called_once_with("GET", "/socket.io/")
    downstream.assert_not_called()


def test_socketio_gate_allows_authorized_connection(commercial_app: Flask) -> None:
    downstream = Mock(return_value=[b"connected"])
    start_response = Mock()
    gate = CommercialLicenseSocketIOGate(downstream, commercial_app)

    def authorize_in_app_context(method: str, path: str) -> bool:
        assert has_app_context()
        assert method == "GET"
        assert path == "/socket.io/"
        return True

    with (
        patch("app_factory.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch(
            "app_factory.CommercialLicenseService.is_request_allowed",
            side_effect=authorize_in_app_context,
        ) as check,
    ):
        response = gate({"PATH_INFO": "/socket.io/", "REQUEST_METHOD": "GET"}, start_response)

    assert list(response) == [b"connected"]
    check.assert_called_once_with("GET", "/socket.io/")
    downstream.assert_called_once()
