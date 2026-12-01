import socket
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


def vpn_connected():
    try:
        with socket.socket(socket.AF_UNIX) as management:
            management.settimeout(0.2)
            management.connect(sys.argv[1])
            management.sendall(b"state\n")
            with management.makefile("rb") as response:
                connected = False
                for line in response:
                    line = line.rstrip()
                    if line == b"END":
                        return connected
                    fields = line.split(b",", 3)
                    if fields[0].isdigit():
                        connected = fields[1:3] == [b"CONNECTED", b"SUCCESS"]
    except OSError:
        pass
    return False


class HealthHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/health":
            self.send_error(404)
            return
        status = 200 if vpn_connected() else 503
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, format, *args):
        pass


if __name__ == "__main__":
    with HTTPServer(("127.0.0.1", 18765), HealthHandler) as server:
        server.serve_forever()
