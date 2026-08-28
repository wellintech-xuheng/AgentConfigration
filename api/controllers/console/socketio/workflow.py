import logging
import time
from collections.abc import Callable
from typing import cast

from flask import Request as FlaskRequest

from configs import dify_config
from core.db.session_factory import session_factory
from extensions.ext_socketio import sio
from libs.passport import PassportService
from libs.token import extract_access_token
from repositories.workflow_collaboration_repository import WorkflowCollaborationRepository
from services.account_service import AccountService
from services.commercial_license_service import CommercialLicenseService
from services.workflow_collaboration_service import WorkflowCollaborationService

repository = WorkflowCollaborationRepository()
collaboration_service = WorkflowCollaborationService(repository, sio)
_commercial_license_service = CommercialLicenseService.from_config()
_commercial_socket_leases: dict[str, float] = {}
_COMMERCIAL_SOCKET_LEASE_SECONDS = 1.0


def _sio_on(event: str) -> Callable[[Callable[..., object]], Callable[..., object]]:
    return cast(Callable[[Callable[..., object]], Callable[..., object]], sio.on(event))


def _is_commercial_socket_event_allowed(sid: str, event: str) -> bool:
    """Revalidate upgraded WebSockets on a short lease and fail closed."""
    if not dify_config.COMMERCIAL_LICENSE_ENABLED:
        return True

    now = time.monotonic()
    if _commercial_socket_leases.get(sid, 0.0) > now:
        return True

    try:
        with sio.app.app_context():
            allowed = _commercial_license_service.is_request_allowed("SOCKET", f"/socket.io/events/{event}")
    except Exception:
        logging.exception("Failed to refresh the commercial license for Socket.IO event %s", event)
        allowed = False

    if allowed:
        _commercial_socket_leases[sid] = now + _COMMERCIAL_SOCKET_LEASE_SECONDS
        return True

    _commercial_socket_leases.pop(sid, None)
    logging.warning("Socket event rejected after commercial license denial (event=%s, sid=%s)", event, sid)
    try:
        sio.disconnect(sid)
    except Exception:
        logging.exception("Failed to disconnect a commercially unauthorized Socket.IO session (sid=%s)", sid)
    return False


@_sio_on("connect")
def socket_connect(sid, environ, auth):
    """
    WebSocket connect event, do authentication here.
    """
    try:
        request_environ = FlaskRequest(environ)
        token = extract_access_token(request_environ)
    except Exception:
        logging.exception("Failed to extract token")
        token = None

    if not token:
        logging.warning("Socket connect rejected: missing token (sid=%s)", sid)
        return False

    try:
        decoded = PassportService().verify(token)
        user_id = decoded.get("user_id")
        if not user_id:
            logging.warning("Socket connect rejected: missing user_id (sid=%s)", sid)
            return False

        with sio.app.app_context(), session_factory.create_session() as session:
            user = AccountService.load_logged_in_account(account_id=user_id, session=session)
            if not user:
                logging.warning("Socket connect rejected: user not found (user_id=%s, sid=%s)", user_id, sid)
                return False
            if not user.has_edit_permission:
                logging.warning("Socket connect rejected: no edit permission (user_id=%s, sid=%s)", user_id, sid)
                return False

            collaboration_service.save_socket_identity(sid, user)
            return True

    except Exception:
        logging.exception("Socket authentication failed")
        return False


@_sio_on("user_connect")
def handle_user_connect(sid, data):
    """
    Handle user connect event. Each session (tab) is treated as an independent collaborator.
    """
    if not _is_commercial_socket_event_allowed(sid, "user_connect"):
        return {"msg": "commercial_license_required"}, 423

    workflow_id = data.get("workflow_id")
    if not workflow_id:
        return {"msg": "workflow_id is required"}, 400

    with sio.app.app_context(), session_factory.create_session() as session:
        result = collaboration_service.authorize_and_join_workflow_room(workflow_id, sid, session=session)
    if not result:
        return {"msg": "unauthorized"}, 401

    user_id, is_leader = result
    return {"msg": "connected", "user_id": user_id, "sid": sid, "isLeader": is_leader}


@_sio_on("disconnect")
def handle_disconnect(sid):
    """
    Handle session disconnect event. Remove the specific session from online users.
    """
    _commercial_socket_leases.pop(sid, None)
    collaboration_service.disconnect_session(sid)


@_sio_on("collaboration_event")
def handle_collaboration_event(sid, data):
    """
    Handle general collaboration events, include:
    1. mouse_move
    2. vars_and_features_update
    3. sync_request (ask leader to update graph)
    4. app_state_update
    5. mcp_server_update
    6. workflow_update
    7. comments_update
    8. node_panel_presence
    9. graph_view_state (session reports tab visibility; drives leader election)
    """
    if not _is_commercial_socket_event_allowed(sid, "collaboration_event"):
        return {"msg": "commercial_license_required"}, 423
    return collaboration_service.relay_collaboration_event(sid, data)


@_sio_on("graph_event")
def handle_graph_event(sid, data):
    """
    Handle graph events - simple broadcast relay.
    """
    if not _is_commercial_socket_event_allowed(sid, "graph_event"):
        return {"msg": "commercial_license_required"}, 423
    return collaboration_service.relay_graph_event(sid, data)
