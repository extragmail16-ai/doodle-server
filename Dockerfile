FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates wget unzip libfontconfig1
RUN wget -q https://github.com/godotengine/godot/releases/download/4.6.3-stable/Godot_v4.6.3-stable_linux.x86_64.zip \
 && unzip -q Godot_v4.6.3-stable_linux.x86_64.zip \
 && mv Godot_v4.6.3-stable_linux.x86_64 /usr/local/bin/godot \
 && rm Godot_v4.6.3-stable_linux.x86_64.zip
WORKDIR /app
COPY . .
CMD ["godot", "--headless", "--path", "/app", "res://server.tscn"]
