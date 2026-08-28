from collections.abc import Callable
from unittest.mock import patch

import pytest
from celery import Task
from celery.exceptions import Retry
from flask import Flask

from extensions.ext_celery import create_flask_task_class
from services.commercial_license_service import CommercialLicenseTaskBlockedError


def _probe_task(app: Flask, on_run: Callable[[], object]) -> Task:
    task_base = create_flask_task_class(app)

    class ProbeTask(task_base):
        name = "tests.commercial_license.probe"

        def run(self) -> object:
            return on_run()

    return ProbeTask()


def test_disabled_gate_does_not_change_community_task_execution() -> None:
    calls: list[str] = []
    task = _probe_task(Flask(__name__), lambda: calls.append("run") or "ok")
    with (
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_ENABLED", False),
        patch(
            "extensions.ext_celery.CommercialLicenseService.is_task_allowed",
            side_effect=AssertionError("disabled gate must not contact Gateway"),
        ),
    ):
        result = task()

    assert result == "ok"
    assert calls == ["run"]


def test_locked_gate_never_enters_business_task_run() -> None:
    calls: list[str] = []
    task = _probe_task(Flask(__name__), lambda: calls.append("run"))
    with (
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_TASK_RETRY_COUNTDOWN_SECONDS", 10),
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_TASK_MAX_RETRIES", 60),
        patch("extensions.ext_celery.CommercialLicenseService.is_task_allowed", return_value=False),
        patch.object(task, "retry", side_effect=Retry("commercial_license_required")) as retry,
    ):
        with pytest.raises(Retry):
            task()

    assert calls == []
    retry.assert_called_once()
    assert retry.call_args.kwargs["countdown"] == 10
    assert retry.call_args.kwargs["max_retries"] == 60
    assert isinstance(retry.call_args.kwargs["exc"], CommercialLicenseTaskBlockedError)


def test_gateway_failure_never_enters_business_task_run() -> None:
    calls: list[str] = []
    task = _probe_task(Flask(__name__), lambda: calls.append("run"))
    with (
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_TASK_RETRY_COUNTDOWN_SECONDS", 10),
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_TASK_MAX_RETRIES", 60),
        patch(
            "extensions.ext_celery.CommercialLicenseService.is_task_allowed",
            side_effect=TimeoutError("TEST-ONLY gateway timeout"),
        ),
        patch.object(task, "retry", side_effect=Retry("commercial_license_required")) as retry,
    ):
        with pytest.raises(Retry):
            task()

    assert calls == []
    assert isinstance(retry.call_args.kwargs["exc"], CommercialLicenseTaskBlockedError)
    assert isinstance(retry.call_args.kwargs["exc"].__cause__, TimeoutError)


def test_exhausted_retry_fails_without_entering_business_task() -> None:
    calls: list[str] = []
    task = _probe_task(Flask(__name__), lambda: calls.append("run"))
    exhausted = CommercialLicenseTaskBlockedError("commercial_license_required")
    with (
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("extensions.ext_celery.CommercialLicenseService.is_task_allowed", return_value=False),
        patch.object(task, "retry", side_effect=exhausted),
    ):
        with pytest.raises(CommercialLicenseTaskBlockedError):
            task()

    assert calls == []


def test_gateway_allow_enters_business_task_once() -> None:
    calls: list[str] = []
    task = _probe_task(Flask(__name__), lambda: calls.append("run") or "ok")
    with (
        patch("extensions.ext_celery.dify_config.COMMERCIAL_LICENSE_ENABLED", True),
        patch("extensions.ext_celery.CommercialLicenseService.is_task_allowed", return_value=True),
    ):
        result = task()

    assert result == "ok"
    assert calls == ["run"]
