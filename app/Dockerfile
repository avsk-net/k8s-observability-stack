# syntax=docker/dockerfile:1
FROM python@sha256:d348349087e79cfc52b4a3eda389c62ff9cee8f71f01cafb9e0f4e3e7eb70c14
WORKDIR /srv
COPY requirements.txt .
RUN pip install --no-cache-dir --disable-pip-version-check -r requirements.txt
COPY obsdemo ./obsdemo
RUN useradd --system --uid 10001 obs
USER 10001
EXPOSE 8080
# one image, three roles: the service (default), the load generator and the alert sink
CMD ["uvicorn", "obsdemo.api:app", "--host", "0.0.0.0", "--port", "8080", "--no-access-log"]
