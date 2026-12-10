import os

import httpx


class ApiError(Exception):
    pass


def request(method, path, *, params=None, payload=None, token=None):
    base_url = os.environ.get("API_BASE_URL", "http://127.0.0.1:8000").rstrip("/")
    headers = {"Authorization": f"Bearer {token}"} if token else None
    try:
        response = httpx.request(method, f"{base_url}{path}", params=params,
                                 json=payload, headers=headers, timeout=5)
    except httpx.RequestError as error:
        if method == "POST":
            message = "Ответ API не получен. Перед повтором проверьте список или карточку заказа."
        else:
            message = "Не удалось связаться с API. Проверьте запуск FastAPI и API_BASE_URL."
        raise ApiError(message) from error

    try:
        data = response.json()
    except ValueError as error:
        raise ApiError(f"API вернул ответ в неожиданном формате (HTTP {response.status_code}).") from error

    if response.is_error:
        detail = data.get("detail") if isinstance(data, dict) else None
        if not isinstance(detail, str):
            detail = "Проверьте значения в форме." if response.status_code == 422 else "Запрос не выполнен."
        raise ApiError(f"{detail} (HTTP {response.status_code})")
    return data
