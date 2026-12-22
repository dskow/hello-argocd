# The hello app, made ready for the Rampart agent. Build from the app/ folder.
# Agent r6.27.10 needs Python 3.13 or older and langchain 0.3 in the app image.
FROM python:3.13-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt "langchain>=0.3,<0.4"
COPY app.py .
ENV PYTHONDONTWRITEBYTECODE=1
USER 10001
EXPOSE 8080
CMD ["gunicorn", "--bind=0.0.0.0:8080", "--workers=2", "--access-logfile=-", "app:app"]
