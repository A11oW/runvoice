"""Регрессия финального shell → app handoff без реального микрофона/буфера."""
from pathlib import Path
import base64
import fcntl
import json
import os
import socket
import stat
import subprocess
import tempfile
import time
import uuid
import wave

ROOT = Path(__file__).resolve().parents[2]
TEXT = "Используй Cypress вместо Playwright."

try:
    with tempfile.TemporaryDirectory(prefix="runvoice-pipeline-") as temporary:
        base = Path(temporary)
        server_script = base / "pipeline-server"
        server_script.write_text("""#!/usr/bin/env python3
import base64, http.server, json, os, pathlib, sys
port_file = pathlib.Path(sys.argv[1])
requests_file = pathlib.Path(sys.argv[2])
text = os.environ.get("TEST_SERVER_TEXT", "")
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        with requests_file.open("a") as log:
            log.write(base64.b64encode(body).decode() + "\\n")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps({"text": text}).encode())
listener = http.server.HTTPServer(("127.0.0.1", 0), Handler)
port_file.write_text(str(listener.server_port))
listener.serve_forever()
""")
        server_script.chmod(0o700)
        server_port_file = base / "server-port"
        server_requests_file = base / "server-requests.jsonl"
        server_proc = subprocess.Popen(
            [str(server_script), str(server_port_file), str(server_requests_file)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            env={**os.environ, "TEST_SERVER_TEXT": TEXT})
        port_deadline = time.time() + 5
        while not server_port_file.exists() and time.time() < port_deadline:
            time.sleep(0.02)
        assert server_port_file.exists(), "Тестовый Whisper-сервер запущен"
        server_port = int(server_port_file.read_text())

        def requests():
            if not server_requests_file.exists():
                return []
            return [base64.b64decode(line) for line in server_requests_file.read_text().splitlines() if line]

        def mark_safe_server(state, model, binary="/test/server"):
            (state / "whisper-server.pid").write_text(str(server_proc.pid))
            (state / "whisper-server.model").write_text(f"{model}|{binary}")

        # Проверяем импорт заглушек до запуска теста. Они исключают обращения
        # к общему пользовательскому буферу даже при регрессии shell-кода.
        probe = subprocess.run(
            ["/bin/bash", "-c", "pbcopy() { return 99; }; export -f pbcopy; /bin/bash -c 'type -t pbcopy'"],
            capture_output=True, text=True, check=True,
        )
        assert probe.stdout.strip() == "function"
        for restore in ("0", "1"):
            state = base / restore
            state.mkdir()
            model = state / "model.bin"
            model.write_bytes(b"test-model")
            pcm = state / "rec.pcm"
            pcm.write_bytes(b"\x10\x00" * 16_000)
            mark_safe_server(state, model)
            marker = state / "unexpected-clipboard-access"
            # Имитируем живой процесс записи с уникальным PCM-путём.
            # stop_recorders завершает только его; звук уже лежит в файле.
            recorder = subprocess.Popen(["tail", "-f", str(pcm)], stdout=subprocess.DEVNULL)
            (state / "pid").write_text(str(recorder.pid))
            environment = {
                **os.environ,
                "DICTATE_STATE_DIR": str(state), "WHISPER_MODEL": str(model),
                "WHISPER_SERVER_BIN": "/test/server", "WHISPER_CLI_BIN": "/nonexistent",
                "WHISPER_SERVER_PORT": str(server_port), "DICTATE_USE_OC": "0",
                "DICTATE_NO_PASTE": "1", "DICTATE_RESTORE_CLIPBOARD": restore,
                "DICTATE_NOTIFY": "0", "HUD_BIN": "/nonexistent", "DICTATE_DRY_RUN": "0",
                "TEST_CLIPBOARD_MARKER": str(marker),
            }
            wrapper = """
pbcopy() { printf called > "$TEST_CLIPBOARD_MARKER"; return 99; }
pbpaste() { printf called > "$TEST_CLIPBOARD_MARKER"; return 99; }
export -f pbcopy pbpaste
exec /bin/bash "$1" stop
"""
            try:
                subprocess.run(["/bin/bash", "-c", wrapper, "test", str(ROOT / "bin/dictate.sh")],
                               env=environment, check=True, timeout=15, capture_output=True)
                result = json.loads((state / "last_result.json").read_text())
                assert result["raw"] == result["fixed"] == TEXT
                assert result["readyAtMilliseconds"] > 0
                assert result["timestamp"] == result["readyAtMilliseconds"] / 1000
                assert (state / "status").read_text() == "done|" + TEXT
                assert not marker.exists(), "App handoff не должен запускать pbcopy/pbpaste"
                assert (state / "last_result.json").stat().st_mode & 0o777 == 0o600
            finally:
                if recorder.poll() is None:
                    recorder.terminate()
                recorder.wait(timeout=3)
        assert len(requests()) == 2, "На каждую остановку — ровно одно финальное распознавание"
        assert all(b'name="no_timestamps"\r\n\r\ntrue' in body for body in requests())
        for streaming in (False, True):
            state = base / ("native-streaming" if streaming else "native-whisper")
            state.mkdir()
            model = state / "model.bin"
            model.write_bytes(b"test-model")
            mark_safe_server(state, model)
            session = state / "sessions" / str(uuid.uuid4())
            session.mkdir(parents=True)
            session.chmod(0o700)
            for name in ("owner.lock", "handler.lock", "writer.lock"):
                lock = session / name
                lock.write_text("")
                lock.chmod(0o600)
            cli_result = state / "last_result.json"
            cli_result.write_text('{"cli":"keep"}')
            cli_out = state / "out.txt"
            cli_out.write_text("cli-out")
            cli_status = state / "status"
            cli_status_bytes = f"done|{uuid.uuid4()}|first line\nsecond | line".encode()
            cli_status.write_bytes(cli_status_bytes)
            wav = session / "capture.wav"
            with wave.open(str(wav), "wb") as audio:
                audio.setnchannels(1)
                audio.setsampwidth(2)
                audio.setframerate(16000)
                audio.writeframes(b"\x10\x00" * 16_000)
            transcript = session / "transcript.txt"
            transcript.write_text(TEXT)
            marker = state / "unexpected-external-process"
            env = {**environment, "DICTATE_STATE_DIR": str(state), "WHISPER_MODEL": str(model),
                   "WHISPER_PROMPT": "Cypress, Playwright", "TEST_CLIPBOARD_MARKER": str(marker),
                   "DICTATE_SESSION_DIR": str(session)}
            if streaming:
                env["DICTATE_MODEL_NAME"] = "Nemotron Multilingual 0.6B"
            native_wrapper = """
pbcopy() { printf clipboard > "$TEST_CLIPBOARD_MARKER"; return 99; }
pbpaste() { printf clipboard > "$TEST_CLIPBOARD_MARKER"; return 99; }
ffmpeg() { printf ffmpeg > "$TEST_CLIPBOARD_MARKER"; return 99; }
export -f pbcopy pbpaste ffmpeg
exec /bin/bash "$@"
"""
            args = [str(ROOT / "bin/dictate.sh"), "finish", str(wav)]
            if streaming:
                args.append(str(transcript))
            before = len(requests())
            subprocess.run(["/bin/bash", "-c", native_wrapper, "test", *args], env=env,
                           check=True, timeout=15, capture_output=True)
            result = json.loads((session / "result.json").read_text())
            assert result["raw"] == result["fixed"] == TEXT
            assert result["model"] == ("Nemotron Multilingual 0.6B" if streaming else "model.bin")
            assert (session / "result.json").stat().st_mode & 0o777 == 0o600
            assert cli_result.read_text() == '{"cli":"keep"}'
            assert cli_out.read_text() == "cli-out", "GUI finish не трогает общие CLI-файлы state"
            assert cli_status.read_bytes() == cli_status_bytes, "GUI finish сохраняет CLI status байт-в-байт"
            assert (state / "status.gui").read_text() == f"done|{session.name}|{TEXT}"
            assert not marker.exists(), "Native finish не запускает ffmpeg или clipboard CLI"
            assert len(requests()) == before + (0 if streaming else 1), "Готовый потоковый текст не распознаётся повторно"
            if not streaming:
                assert b'Cypress, Playwright' in requests()[-1]
                assert (state / "whisper-server.safe").read_text().startswith(f"{model}|")
            assert TEXT not in (state / "dictate.log").read_text()

        trial = subprocess.run(["/bin/bash", "-c", native_wrapper, "test", *args],
                               env={**env, "DICTATE_DRY_RUN": "1"}, check=True,
                               timeout=15, capture_output=True, text=True)
        assert trial.stdout == f"RAW:   {TEXT}\nFIXED: {TEXT}\n"
        assert cli_result.read_text() == '{"cli":"keep"}'
        assert TEXT not in (state / "dictate.log").read_text()

        # GUI finish держит отдельный каталог и для вывода whisper-cli;
        # старые пути общего state остаются для CLI-вызовов.
        state = base / "native-cli"
        state.mkdir()
        model = state / "model.bin"
        model.write_bytes(b"test-model")
        session = state / "sessions" / str(uuid.uuid4())
        session.mkdir(parents=True)
        session.chmod(0o700)
        for name in ("owner.lock", "handler.lock", "writer.lock"):
            lock = session / name
            lock.write_text("")
            lock.chmod(0o600)
        cli_result = state / "last_result.json"
        cli_result.write_text('{"cli":"keep"}')
        cli_out = state / "out.txt"
        cli_out.write_text("cli-out")
        cli_status = state / "status"
        cli_status_bytes = f"done|{uuid.uuid4()}|first line\nsecond | line".encode()
        cli_status.write_bytes(cli_status_bytes)
        wav = session / "capture.wav"
        with wave.open(str(wav), "wb") as audio:
            audio.setnchannels(1)
            audio.setsampwidth(2)
            audio.setframerate(16000)
            audio.writeframes(b"\x10\x00" * 16_000)
        fake_cli = state / "fake-whisper-cli"
        fake_cli.write_text("""#!/bin/sh
python3 -c 'import fcntl, sys
for path in sys.argv[1:]:
    f = open(path, "r+b")
    try:
        fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        continue
    sys.exit(1)
sys.exit(0)' "$DICTATE_SESSION_DIR/handler.lock" "$DICTATE_SESSION_DIR/writer.lock" || exit 1
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "-of" ]; then shift; out="$1"; fi
  shift
done
printf '%s' "$FAKE_CLI_TEXT" > "${out}.txt"
""")
        fake_cli.chmod(0o700)
        cli_env = {**environment, "DICTATE_STATE_DIR": str(state), "WHISPER_MODEL": str(model),
                   "WHISPER_SERVER_BIN": "/nonexistent", "WHISPER_CLI_BIN": str(fake_cli),
                   "WHISPER_SERVER_PORT": "1", "DICTATE_SESSION_DIR": str(session),
                   "FAKE_CLI_TEXT": TEXT, "DICTATE_NOTIFY": "0", "HUD_BIN": "/nonexistent"}
        subprocess.run(["/bin/bash", str(ROOT / "bin/dictate.sh"), "finish", str(wav)],
                       env=cli_env, check=True, timeout=15, capture_output=True)
        assert (session / "out.txt").read_text() == TEXT
        assert (session / "out.txt").stat().st_mode & 0o777 == 0o600
        assert cli_out.read_text() == "cli-out"
        assert json.loads((session / "result.json").read_text())["fixed"] == TEXT
        assert cli_result.read_text() == '{"cli":"keep"}'
        assert cli_status.read_bytes() == cli_status_bytes, "GUI finish сохраняет CLI status байт-в-байт"
        assert (state / "status.gui").read_text() == f"done|{session.name}|{TEXT}"

        # Запущенный скриптом сервер пишет контрольный текст в оба потока.
        # Ранее вывод попадал в whisper-server.log.
        state = base / "whisper-diagnostics"
        state.mkdir()
        executable = state / "fake-whisper"
        executable.write_text(
            '#!/bin/sh\n: > "$TEST_WORKER_STARTED"\n'
            'printf "PRIVATE_WORKER_STDOUT\\n"\n'
            'printf "PRIVATE_WORKER_STDERR\\n" >&2\n'
        )
        executable.chmod(0o700)
        old_log = state / "whisper-server.log"
        old_log.write_text("existing diagnostics\n")
        started = state / "worker-started"
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as unlistened:
            unlistened.bind(("127.0.0.1", 0))
            subprocess.run(
                ["/bin/bash", str(ROOT / "bin/dictate.sh"), "warmup"],
                env={**environment, "DICTATE_STATE_DIR": str(state), "WHISPER_MODEL": str(model),
                     "WHISPER_SERVER_BIN": str(executable), "WHISPER_SERVER_PORT": str(unlistened.getsockname()[1]),
                     "TEST_WORKER_STARTED": str(started)},
                check=True, timeout=15, capture_output=True,
            )
        assert started.exists()
        assert old_log.read_text() == "existing diagnostics\n"
        assert "warmup: не удалось запустить сервер" in (state / "dictate.log").read_text()

        # C4: ранее запущенный Whisper (свой старый процесс и чужая старая конфигурация)
        # с ненаправленным выводом не должен добавлять диагностику в старый журнал.
        def fake_server_script(directory):
            script = directory / "fake-whisper-server"
            script.write_text("""#!/usr/bin/env python3
import http.server, json, os, pathlib, sys
port = 0
for index, argument in enumerate(sys.argv):
    if argument == "--port" and index + 1 < len(sys.argv):
        port = int(sys.argv[index + 1])
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        self.rfile.read(length)
        marker = os.environ.get("TEST_SERVER_MARKER", "PRIVATE_STDIO_MARKER")
        print(marker, flush=True)
        print(marker, file=sys.stderr, flush=True)
        requests_file = os.environ.get("TEST_SERVER_REQUESTS")
        if requests_file:
            with pathlib.Path(requests_file).open("a") as log:
                log.write(f"{os.getpid()} request\\n")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps({"text": os.environ.get("TEST_SERVER_TEXT", "TEXT")}).encode())
http.server.HTTPServer(("127.0.0.1", port), Handler).serve_forever()
""")
            script.chmod(0o700)
            return script

        def free_port():
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
                probe.bind(("127.0.0.1", 0))
                return probe.getsockname()[1]

        def wait_port(port, timeout=5):
            deadline = __import__("time").time() + timeout
            while __import__("time").time() < deadline:
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                        return
                except OSError:
                    __import__("time").sleep(0.05)
            raise AssertionError(f"Порт {port} не открылся")

        def make_session(state):
            session = state / "sessions" / str(uuid.uuid4())
            session.mkdir(parents=True)
            session.chmod(0o700)
            for name in ("owner.lock", "handler.lock", "writer.lock"):
                lock = session / name
                lock.write_text("")
                lock.chmod(0o600)
            wav = session / "capture.wav"
            with wave.open(str(wav), "wb") as audio:
                audio.setnchannels(1)
                audio.setsampwidth(2)
                audio.setframerate(16000)
                audio.writeframes(b"\x10\x00" * 16_000)
            return session, wav

        server_bin = fake_server_script(base)
        old_servers = []
        try:
            for own in (True, False):
                state = base / ("old-own-server" if own else "old-foreign-server")
                state.mkdir()
                model = state / "model.bin"
                model.write_bytes(b"test-model")
                old_log = state / "whisper-server.log"
                old_log.write_text("existing diagnostics\n")
                log_handle = old_log.open("a")
                port = free_port()
                old = subprocess.Popen(
                    [str(server_bin), "-m", str(model), "--host", "127.0.0.1", "--port", str(port)],
                    stdout=log_handle, stderr=subprocess.STDOUT,
                    env={**os.environ, "TEST_SERVER_MARKER": "PRIVATE_STDIO_MARKER",
                         "TEST_SERVER_REQUESTS": str(state / "server-requests"), "TEST_SERVER_TEXT": TEXT},
                )
                old_servers.append(old)
                log_handle.close()
                wait_port(port)
                session, wav = make_session(state)
                request_log = state / "server-requests"
                if own:
                    (state / "whisper-server.pid").write_text(str(old.pid))
                    (state / "whisper-server.model").write_text(f"{model}|{server_bin}")
                else:
                    (state / "whisper-server.model").unlink(missing_ok=True)
                fake_cli = state / "fake-whisper-cli"
                fake_cli.write_text("""#!/bin/sh
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "-of" ]; then shift; out="$1"; fi
  shift
done
printf '%s' "$FAKE_CLI_TEXT" > "${out}.txt"
""")
                fake_cli.chmod(0o700)
                env = {**environment, "DICTATE_STATE_DIR": str(state), "WHISPER_MODEL": str(model),
                       "WHISPER_SERVER_BIN": str(server_bin) if own else "/nonexistent",
                       "WHISPER_CLI_BIN": "/nonexistent" if own else str(fake_cli),
                       "WHISPER_SERVER_PORT": str(port), "DICTATE_SESSION_DIR": str(session),
                       "FAKE_CLI_TEXT": TEXT, "TEST_SERVER_TEXT": TEXT,
                       "TEST_SERVER_MARKER": "PRIVATE_STDIO_MARKER",
                       "TEST_SERVER_REQUESTS": str(request_log),
                       "DICTATE_NOTIFY": "0", "HUD_BIN": "/nonexistent"}
                subprocess.run(["/bin/bash", str(ROOT / "bin/dictate.sh"), "finish", str(wav)],
                               env=env, check=True, timeout=20, capture_output=True)
                assert old_log.read_text() == "existing diagnostics\n", "Старый журнал Whisper не пополняется"
                if own:
                    old.wait(timeout=5)
                    assert json.loads((session / "result.json").read_text())["fixed"] == TEXT
                    new_pid_file = state / "whisper-server.pid"
                    assert new_pid_file.exists(), "Новый безопасный сервер запущен"
                    new_pid = int(new_pid_file.read_text())
                    assert new_pid != old.pid
                    lines = request_log.read_text().splitlines() if request_log.exists() else []
                    assert lines and all(line.startswith(f"{new_pid} ") for line in lines), \
                        "Старый сервер не получал запрос, запрос ушёл в новый безопасный сервер"
                    try:
                        os.kill(new_pid, 15)
                    except OSError:
                        pass
                else:
                    assert old.poll() is None, "Чужой сервер не останавливается"
                    assert not request_log.exists(), "Чужой сервер с небезопасным выводом не используется"
                    assert (session / "out.txt").read_text() == TEXT
                    assert json.loads((session / "result.json").read_text())["fixed"] == TEXT
            # Маркер указывает на безопасный PID, но слушает порт другой
            # (небезопасный) процесс: горячий путь не связывает их и уходит в fallback.
            state = base / "old-mismatch-server"
            state.mkdir()
            model = state / "model.bin"
            model.write_bytes(b"test-model")
            old_log = state / "whisper-server.log"
            old_log.write_text("existing diagnostics\n")
            log_handle = old_log.open("a")
            port = free_port()
            old = subprocess.Popen(
                [str(server_bin), "-m", str(model), "--host", "127.0.0.1", "--port", str(port)],
                stdout=log_handle, stderr=subprocess.STDOUT,
                env={**os.environ, "TEST_SERVER_MARKER": "PRIVATE_STDIO_MARKER",
                     "TEST_SERVER_REQUESTS": str(state / "server-requests"), "TEST_SERVER_TEXT": TEXT},
            )
            old_servers.append(old)
            log_handle.close()
            wait_port(port)
            dummy = subprocess.Popen(["/bin/sleep", "60"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            old_servers.append(dummy)
            session, wav = make_session(state)
            (state / "whisper-server.pid").write_text(str(dummy.pid))
            (state / "whisper-server.model").write_text(f"{model}|{server_bin}")
            fake_cli = state / "fake-whisper-cli"
            fake_cli.write_text("""#!/bin/sh
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "-of" ]; then shift; out="$1"; fi
  shift
done
printf '%s' "$FAKE_CLI_TEXT" > "${out}.txt"
""")
            fake_cli.chmod(0o700)
            env = {**environment, "DICTATE_STATE_DIR": str(state), "WHISPER_MODEL": str(model),
                   "WHISPER_SERVER_BIN": str(server_bin), "WHISPER_CLI_BIN": str(fake_cli),
                   "WHISPER_SERVER_PORT": str(port), "DICTATE_SESSION_DIR": str(session),
                   "FAKE_CLI_TEXT": TEXT, "DICTATE_NOTIFY": "0", "HUD_BIN": "/nonexistent"}
            subprocess.run(["/bin/bash", str(ROOT / "bin/dictate.sh"), "finish", str(wav)],
                           env=env, check=True, timeout=20, capture_output=True)
            assert old_log.read_text() == "existing diagnostics\n"
            assert old.poll() is None and not (state / "server-requests").exists()
            assert json.loads((session / "result.json").read_text())["fixed"] == TEXT
            assert not (state / "whisper-server.safe").exists()
            dummy.wait(timeout=5)
        finally:
            for proc in old_servers:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        proc.kill()

        # C3: копия GUI-статуса пишется в каталог сессии, а не в общий state.
        state = base / "status-temp"
        state.mkdir()
        model = state / "model.bin"
        model.write_bytes(b"test-model")
        mark_safe_server(state, model)
        session, wav = make_session(state)
        cli_status = state / "status"
        cli_status_bytes = f"done|{uuid.uuid4()}|first line\nsecond | line".encode()
        cli_status.write_bytes(cli_status_bytes)
        cli_status.chmod(0o600)
        status_file = state / "status.gui"
        status_file.write_text("existing")
        os.chflags(status_file, stat.UF_IMMUTABLE)
        try:
            env = {**environment, "DICTATE_STATE_DIR": str(state), "WHISPER_MODEL": str(model),
                   "DICTATE_SESSION_DIR": str(session), "WHISPER_PROMPT": "Cypress",
                   "DICTATE_NOTIFY": "0", "HUD_BIN": "/nonexistent"}
            failed_status = subprocess.run(["/bin/bash", str(ROOT / "bin/dictate.sh"), "finish", str(wav)],
                                           env=env, timeout=20, capture_output=True)
        finally:
            os.chflags(status_file, 0)
        assert failed_status.returncode != 0, "Отказ атомарной замены статуса не считается успехом"
        assert status_file.read_text() == "existing"
        assert cli_status.read_bytes() == cli_status_bytes, "CLI status не меняется при отказе GUI-статуса"
        assert (session / "status.tmp").exists()
        assert TEXT in (session / "status.tmp").read_text()
        assert json.loads((session / "result.json").read_text())["fixed"] == TEXT
        assert not list(state.glob("status.*.tmp")), "Временная копия GUI-статуса не остаётся в общем state"

        # C3: отказ публикации done (lock удерживается дольше таймаута)
        # не считается успехом, готовый result.json сохраняется.
        state = base / "status-publish-fail"
        state.mkdir()
        model = state / "model.bin"
        model.write_bytes(b"test-model")
        mark_safe_server(state, model)
        session, wav = make_session(state)
        cli_status = state / "status"
        cli_status_bytes = f"done|{uuid.uuid4()}|first line\nsecond | line".encode()
        cli_status.write_bytes(cli_status_bytes)
        cli_status.chmod(0o600)
        status_lock = state / "status.gui.lock"
        status_lock.write_text("")
        status_lock.chmod(0o600)
        lock_handle = status_lock.open("r+")
        fcntl.lockf(lock_handle, fcntl.LOCK_EX)
        try:
            env = {**environment, "DICTATE_STATE_DIR": str(state), "WHISPER_MODEL": str(model),
                   "DICTATE_SESSION_DIR": str(session), "WHISPER_PROMPT": "Cypress",
                   "DICTATE_NOTIFY": "0", "HUD_BIN": "/nonexistent"}
            failed = subprocess.run(["/bin/bash", str(ROOT / "bin/dictate.sh"), "finish", str(wav)],
                                    env=env, timeout=20, capture_output=True)
        finally:
            fcntl.lockf(lock_handle, fcntl.LOCK_UN)
            lock_handle.close()
        assert failed.returncode != 0, "Отказ публикации done возвращает ошибку"
        assert cli_status.read_bytes() == cli_status_bytes, "CLI status не перезаписывается при отказе GUI done"
        assert not (state / "status.gui").exists() or "done|" not in (state / "status.gui").read_text()
        result = json.loads((session / "result.json").read_text())
        assert result["fixed"] == TEXT, "Готовый результат не удаляется при отказе публикации done"
finally:
    if 'server_proc' in globals() and server_proc.poll() is None:
        server_proc.terminate()
        try:
            server_proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            server_proc.kill()

print("OK: 4 handoff, словарь, тайминги, права; dry-run и приватность журналов")
