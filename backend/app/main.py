# ==============================================================================
# FILE OVERVIEW: backend/app/main.py
# ==============================================================================
# Plain English: This is the "front door" (entry point) of the BakeBridge
# backend server. When we start the backend, Python runs this file first to
# build the entire web API app.
#
# How it fits into BakeBridge:
#   Admin Dashboard (browser) / WhatsApp / Razorpay
#       --> calls this FastAPI app (main.py)
#       --> passes through security checks (CORS + security headers)
#       --> gets routed to the right feature file (auth, bakery, payments, etc.)
#
# Analogy: Think of this file as the main reception desk of the BakeBridge
# office. It opens the doors, checks who is allowed to visit, stamps security
# labels on outgoing envelopes, and directs every visitor to the right department.
# ==============================================================================

# Import FastAPI (the web framework that builds our API),
# Request (represents the incoming message from a browser or app),
# and Response (represents the reply our server sends back).
from fastapi import FastAPI, Request, Response
# Import CORSMiddleware: CORS = "Cross-Origin Resource Sharing".
# It is a security rule in browsers that controls which frontend websites
# are allowed to talk to this backend server.
from fastapi.middleware.cors import CORSMiddleware

# Import the combined router (a folder of all our API URLs/endpoints like
# /auth, /bakery, /payments, /whatsapp) from router.py.
from app.api.v1.router import api_router
# Import Settings (type blueprint for config values) and get_settings (loader
# that reads our .env file) from config.py.
from app.core.config import Settings, get_settings


# ------------------------------------------------------------------------------
# FUNCTION: create_app
# WHAT: Builds, configures, and returns the FastAPI web application object.
# WHY:  Putting app creation inside a function ("app factory pattern") makes
#       it easy to create a fresh copy of the app with custom test settings
#       during automated testing, instead of hard-coding everything globally.
# INPUTS:
#   - settings_override (Settings | None, optional): A custom Settings object
#     used mainly in tests. "Settings | None" means it can be Settings OR empty.
# OUTPUTS:
#   - FastAPI: The fully wired web server object ready to handle requests.
# HOW (step-by-step):
#   1. Load settings (use the test override if given, else read .env).
#   2. Create the FastAPI app (hide API docs in production for safety).
#   3. Attach CORS middleware so only approved websites can call our API.
#   4. Attach custom security-header middleware to protect browser responses.
#   5. Register simple "health check" URLs so monitors can tell if we're alive.
#   6. Plug in all version-1 API routes under /api/v1.
#   7. Return the finished app.
# ------------------------------------------------------------------------------
def create_app(settings_override: Settings | None = None) -> FastAPI:
    # Use settings_override if passed in; otherwise call get_settings().
    # The "or" keyword picks the first value that is not None/empty.
    settings = settings_override or get_settings()

    # Create the FastAPI server instance with a title and version number.
    app = FastAPI(
        title=settings.app_name,
        version="1.0.0",
        # "/docs" (Swagger UI) and "/redoc" are auto-generated test pages.
        # In production (live website), we set them to None (turn them off)
        # so hackers cannot browse a map of all our API endpoints.
        docs_url="/docs" if settings.environment != "production" else None,
        redoc_url="/redoc" if settings.environment != "production" else None,
    )

    # Middleware = a security checkpoint that EVERY request passes through
    # before reaching the endpoint (like airport security).
    # Here we add CORS rules so only trusted frontend URLs can call us.
    app.add_middleware(
        CORSMiddleware,
        # Only these website addresses (e.g., localhost:3000, admin.bakebridge.shop)
        # are allowed to send browser requests to our backend.
        allow_origins=settings.cors_origins,
        # Allow cookies / Authorization login headers to be sent cross-origin.
        allow_credentials=True,
        # Allow only these HTTP actions (read, create, replace, update, delete, preflight).
        allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
        # Allow only these request headers (like our login Bearer token and JSON type).
        allow_headers=["Authorization", "Content-Type", "Accept"],
    )

    # --------------------------------------------------------------------------
    # MIDDLEWARE FUNCTION: add_security_headers
    # WHAT: Adds extra safety stamps (HTTP headers) to every server reply.
    # WHY:  Tells the user's browser to turn on built-in protections against
    #       common web attacks (clickjacking, fake file types, data caching).
    # INPUTS:
    #   - request (Request): The incoming HTTP request.
    #   - call_next: A function representing the next step (the actual endpoint).
    # OUTPUTS:
    #   - Response: The server's reply, now carrying extra security headers.
    # HOW:
    #   1. Let the request run normally using "await call_next(request)".
    #   2. Stamp security headers onto the outgoing response.
    #   3. If the URL is an auth (login) endpoint, forbid browser caching.
    #   4. Return the stamped response to the browser.
    # --------------------------------------------------------------------------
    # "@app.middleware('http')" is a decorator (a sticky label) that tells FastAPI:
    # "Run this function automatically on every single HTTP request."
    @app.middleware("http")
    # "async def" means this function can pause cleanly while waiting for I/O
    # (like database or network work) without freezing the entire server.
    async def add_security_headers(request: Request, call_next) -> Response:
        # Forward the request to the actual API endpoint and wait ("await") for its reply.
        response = await call_next(request)
        # "nosniff": Stops browsers from guessing a file's type (prevents disguised scripts).
        response.headers["X-Content-Type-Options"] = "nosniff"
        # "DENY": Blocks other websites from embedding our API inside a hidden iframe (prevents clickjacking).
        response.headers["X-Frame-Options"] = "DENY"
        # Controls how much of the current URL is shared when clicking links to other sites.
        response.headers["Referrer-Policy"] = "strict-origin-when-cross-origin"
        # Extra safety for login/auth routes: check if URL starts with "/api/v1/auth".
        if request.url.path.startswith(f"{settings.api_v1_prefix}/auth"):
            # "no-store": Tells browsers/proxies NOT to save sensitive login replies in cache/disk.
            response.headers["Cache-Control"] = "no-store"
        # Send the response (with the new security headers attached) back to the caller.
        return response

    # --------------------------------------------------------------------------
    # ENDPOINT: health_check
    # WHAT: Simple "Are you awake?" endpoint reachable at /, /health, and /api/v1/health.
    # WHY:  Cloud hosting platforms (like Render/Railway) and developers ping this
    #       URL to confirm the server started correctly and hasn't crashed.
    # INPUTS:  None.
    # OUTPUTS: A tiny JSON dictionary saying status is "ok".
    # HOW:     Just returns a hard-coded dictionary; FastAPI converts it to JSON.
    # --------------------------------------------------------------------------
    # Stacking three @app.get(...) decorators connects all three URLs to the same function.
    # "tags=['Health']" groups it neatly under a "Health" heading in /docs.
    @app.get("/", tags=["Health"])
    @app.get("/health", tags=["Health"])
    @app.get(f"{settings.api_v1_prefix}/health", tags=["Health"])
    def health_check() -> dict[str, str]:
        # Returning a Python dict automatically becomes a JSON response: {"status": "ok", ...}.
        return {"status": "ok", "service": "bakebridge-admin-api"}

    # Connect all our real feature endpoints (auth, dashboard, bakery, inquiries,
    # payments, whatsapp) under the prefix "/api/v1".
    # Example: "/auth/me" inside auth.py becomes "/api/v1/auth/me".
    app.include_router(api_router, prefix=settings.api_v1_prefix)
    # Hand back the finished FastAPI application.
    return app


# Actually build the app once when this module is imported.
# The server launcher (e.g., uvicorn app.main:app) looks for this variable named "app".
app = create_app()
