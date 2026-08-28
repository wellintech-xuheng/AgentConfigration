from unittest.mock import Mock, call, patch

import pytest
from flask import Flask, has_app_context

from controllers.console.socketio import workflow


@pytest.fixture(autouse=True)
def socketio_app_context() -> None:
    workflow._commercial_socket_leases.clear()
    with patch.object(workflow.sio, "app", Flask("commercial-socket-event-test"), create=True):
        yield
    workflow._commercial_socket_leases.clear()


def test_disabled_event_gate_preserves_community_behavior() -> None:
    check = Mock(side_effect=AssertionError("disabled gate must not contact Gateway"))

    with (
        patch.object(workflow.dify_config, "COMMERCIAL_LICENSE_ENABLED", False),
        patch.object(workflow._commercial_license_service, "is_request_allowed", check),
    ):
        assert workflow._is_commercial_socket_event_allowed("sid-1", "graph_event") is True

    check.assert_not_called()


def test_event_gate_reuses_short_lease_then_revalidates_and_disconnects() -> None:
    authorization_results = iter([True, False])

    def authorize_in_app_context(method: str, path: str) -> bool:
        assert has_app_context()
        assert method == "SOCKET"
        assert path == "/socket.io/events/graph_event"
        return next(authorization_results)

    with (
        patch.object(workflow.dify_config, "COMMERCIAL_LICENSE_ENABLED", True),
        patch.object(workflow.time, "monotonic", side_effect=[10.0, 10.5, 11.1]),
        patch.object(
            workflow._commercial_license_service,
            "is_request_allowed",
            side_effect=authorize_in_app_context,
        ) as check,
        patch.object(workflow.sio, "disconnect") as disconnect,
    ):
        assert workflow._is_commercial_socket_event_allowed("sid-1", "graph_event") is True
        assert workflow._is_commercial_socket_event_allowed("sid-1", "graph_event") is True
        assert workflow._is_commercial_socket_event_allowed("sid-1", "graph_event") is False

    assert check.call_args_list == [
        call("SOCKET", "/socket.io/events/graph_event"),
        call("SOCKET", "/socket.io/events/graph_event"),
    ]
    disconnect.assert_called_once_with("sid-1")
    assert "sid-1" not in workflow._commercial_socket_leases


@pytest.mark.parametrize("failure", [RuntimeError("invalid"), TimeoutError("timeout")])
def test_event_gate_fails_closed_and_disconnects_when_gateway_check_raises(failure: Exception) -> None:
    with (
        patch.object(workflow.dify_config, "COMMERCIAL_LICENSE_ENABLED", True),
        patch.object(workflow._commercial_license_service, "is_request_allowed", side_effect=failure),
        patch.object(workflow.sio, "disconnect") as disconnect,
    ):
        assert workflow._is_commercial_socket_event_allowed("sid-2", "collaboration_event") is False

    disconnect.assert_called_once_with("sid-2")


def test_denied_collaboration_event_is_not_relayed() -> None:
    with (
        patch.object(workflow, "_is_commercial_socket_event_allowed", return_value=False),
        patch.object(workflow.collaboration_service, "relay_collaboration_event") as relay,
    ):
        result = workflow.handle_collaboration_event("sid-3", {"type": "mouse_move"})

    assert result == ({"msg": "commercial_license_required"}, 423)
    relay.assert_not_called()


def test_disconnect_clears_commercial_event_lease() -> None:
    workflow._commercial_socket_leases["sid-4"] = 100.0

    with patch.object(workflow.collaboration_service, "disconnect_session") as disconnect_session:
        workflow.handle_disconnect("sid-4")

    assert "sid-4" not in workflow._commercial_socket_leases
    disconnect_session.assert_called_once_with("sid-4")
