import os
from dataclasses import dataclass
from secrets import compare_digest, token_urlsafe
from typing import Annotated

from fastapi import Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from itsdangerous import BadData, URLSafeTimedSerializer

SESSION_SECONDS = 12 * 60 * 60
serializer = URLSafeTimedSerializer(os.environ.get("SESSION_SECRET") or token_urlsafe(32),
                                    salt="coursework-session")
bearer = HTTPBearer(auto_error=False)


@dataclass(frozen=True)
class Session:
    customer_id: int | None

    @property
    def is_admin(self):
        return self.customer_id is None


def issue_token(customer_id: int | None):
    return serializer.dumps({"customer_id": customer_id})


def authenticated_session(credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)]):
    if credentials is not None:
        try:
            data = serializer.loads(credentials.credentials, max_age=SESSION_SECONDS)
            return Session(customer_id=data["customer_id"])
        except BadData:
            pass
    raise HTTPException(401, "Войдите снова", headers={"WWW-Authenticate": "Bearer"})


ActiveSession = Annotated[Session, Depends(authenticated_session)]


def admin_session(session: ActiveSession):
    if not session.is_admin:
        raise HTTPException(403, "Требуется доступ администратора")
    return session


AdminSession = Annotated[Session, Depends(admin_session)]


def check_admin_password(password: str):
    if not compare_digest(password.encode(), b"admin"):
        raise HTTPException(403, "Неверный пароль администратора")
