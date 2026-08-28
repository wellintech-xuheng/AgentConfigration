from services.errors.base import BaseServiceError


class WorkSpaceNotAllowedCreateError(BaseServiceError):
    pass


class WorkSpaceNotFoundError(BaseServiceError):
    pass


class WorkspacesLimitExceededError(BaseServiceError):
    pass


class CommercialWorkspaceLimitError(BaseServiceError):
    """Commercial mode already has its one permitted workspace."""


class CommercialWorkspaceStateError(BaseServiceError):
    """Existing Community data is incompatible with single-workspace mode."""
