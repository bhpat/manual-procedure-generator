FROM python:3.12-slim

# Step 1 - Install dependencies
WORKDIR /app

# Step 2 - Copy only requirements.txt
COPY requirements.txt /app

# Step 3 - Install pip dependencies
RUN pip install --no-cache-dir -r requirements.txt

# Step 4 - Copy the rest of the files
COPY . .
ENV PYTHONUNBUFFERED=1

# Expose the application port
EXPOSE 80

ENV HOST=0.0.0.0
ENV PORT=80

CMD ["python", "app.py"]
