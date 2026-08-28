from pydantic import Field, PositiveInt
from pydantic_settings import BaseSettings


class CommercialLicenseConfig(BaseSettings):
    """Independent commercial offline-license controls for Community deployments."""

    COMMERCIAL_LICENSE_ENABLED: bool = Field(
        default=False,
        description="Require the local commercial license boundary when true.",
    )
    COMMERCIAL_LICENSE_GATEWAY_URL: str = Field(
        default="http://commercial_license_gateway:8080",
        description="Internal-only commercial license gateway base URL.",
    )
    COMMERCIAL_LICENSE_REQUEST_TIMEOUT_MS: PositiveInt = Field(
        default=1500,
        description="Fail-closed timeout for internal license checks.",
    )
    COMMERCIAL_LICENSE_TASK_RETRY_COUNTDOWN_SECONDS: PositiveInt = Field(
        default=10,
        description="Delay before a license-blocked Celery task is retried.",
    )
    COMMERCIAL_LICENSE_TASK_MAX_RETRIES: PositiveInt = Field(
        default=60,
        description="Maximum bounded retries before a license-blocked Celery task fails.",
    )
