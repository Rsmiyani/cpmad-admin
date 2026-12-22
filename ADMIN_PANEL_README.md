# BakeBridge — Admin Panel Functional Specification

This document defines the requirements and architecture for the **BakeBridge Single-Bakery Admin Panel**. It focuses strictly on day-to-day order operations, customer lookup, and WhatsApp notification tracking—without multi-baker management or a cake catalog editor.

---

## Scope & Core Principles

- **Single-bakery workflow:** Orders come directly to one bakery (primarily via WhatsApp). The admin reviews, confirms, updates statuses, and manages payments in one place.
- **Out of scope for V1:**
  - Multi-baker / vendor management or baker approval queues.
  - Cake catalog / category CRUD pages (managed via the imported JSON/PDF catalogue for now).
  - Public registration, social login, or customer-facing login on the admin portal.
- **Design System:**
  - Typography: **Nunito Sans**
  - Colors: Primary `#FF8A00`, Text `#542D17`, Background `#FFF8EF`, Secondary Accent `#F57591`, Cards `#FFFFFF`
  - UI Style: Light theme, `16px` rounded corners, soft shadows, generous spacing, responsive desktop/tablet/mobile layouts.
- **Stack:** Flutter Web (Riverpod, Dio, GoRouter, `fl_chart`) · FastAPI (SQLAlchemy, Alembic) · Supabase PostgreSQL, Auth (6-digit Email 2FA), & Storage · Meta WhatsApp Cloud API (`v21.0`).

---

## Module 1 — Dashboard Overview

A single-screen operational snapshot showing what needs attention right now and how the bakery is performing.

### KPI Cards
| Metric | Description |
| :--- | :--- |
| **Pending Confirmations** | New WhatsApp orders and custom cake requests waiting for admin review/approval. |
| **Preparing Today** | Orders currently in `PREPARING` status scheduled for today. |
| **Ready / Dispatched** | Orders marked `READY` for pickup or `DISPATCHED` for delivery today. |
| **Today's Revenue** | Total confirmed/paid order value for the current day (INR). |
| **Pending Payments** | Count and total amount of orders awaiting payment confirmation. |

### Charts & Activity Widgets
- **Orders Over Time:** Simple line/bar chart with **Daily / Weekly / Monthly** toggle.
- **Top Cake Categories:** Breakdown of most-ordered categories/cake types.
- **Monthly Revenue Summary:** Running total for the current month.
- **Quick Alerts & 2-Day Schedule:** Upcoming pickups and deliveries for today and tomorrow, plus unreviewed custom cake requests or open support inquiries.
- **Pending Confirmations Queue:** Shortcut list to jump straight into approving pending orders.
- **Recent Orders Feed:** Latest orders with status badges and quick navigation to the order detail view.

---

## Module 2 — Orders *(Core Module)*

The central workspace for managing WhatsApp and custom cake orders end-to-end.

### Orders List View
- **Search:** By Order ID (e.g., `BB1001`), customer name, or WhatsApp phone number.
- **Filters:**
  - Order Status (`PENDING`, `CONFIRMED`, `PREPARING`, `READY`, `DISPATCHED`, `COMPLETED`, `CANCELLED`)
  - Payment Status (`PENDING`, `PAID`, `REFUNDED` — *to be wired on the backend order schema*)
  - Fulfilment Type (`pickup`, `delivery`)
- **Columns:** Order ID, Customer, Items / Weight summary, Fulfilment & Slot, Total (₹), Payment Status, Order Status, Quick Actions.

### Order Detail View
Displays all information required to bake, confirm, and dispatch the order:
- **Customer Info:** Name and WhatsApp phone number (clickable link/reference).
- **Cake Details:** Product code (e.g., `GK-01`), cake name, selected weight (`500 GM` – `5 KG`), quantity, unit price snapshot, line total, and final total.
- **Custom Cake Reference (if applicable):** Attached reference photos (loaded securely via short-lived signed URLs from private Supabase Storage bucket `custom-cake-images`), flavour, and notes.
- **Message / Notes:** Cake message, eggless preference, occasion, and photo captions.
- **Fulfilment & Schedule:**
  - **Pickup:** Requested pickup date and time slot.
  - **Delivery:** Shared Google Maps pin/link (from WhatsApp location sharing) + place name/address if provided.
- **Payment Status:** Current payment state and amount due/received.

### Single-Click Action Buttons → 12 Meta-Approved WhatsApp Templates

Each operational action updates the order status/state in PostgreSQL and triggers the corresponding **Meta-approved WhatsApp Utility template**:

| Admin Action Button | Target State / Event | Meta Template Name |
| :--- | :--- | :--- |
| *(Automatic on new order)* | Order created via WhatsApp | `order_received` |
| **Confirm** | `PENDING` → `CONFIRMED` | `order_confirmation` |
| *(Payment reminder)* | Payment due / pending | `payment_pending` |
| **Mark Payment Received** | Payment → `PAID` | `payment_received` |
| **Start Preparing** | `CONFIRMED` → `PREPARING` | `order_preparing` |
| **Mark Ready** | `PREPARING` → `READY` | `order_ready` |
| **Send Pickup Reminder** | Reminder before pickup slot | `pickup_reminder` |
| **Dispatch** | `READY` → `DISPATCHED` | `order_dispatched` |
| **Modify** | Order items/notes updated | `order_modified` |
| **Reschedule** | Pickup/delivery date or slot changed | `order_rescheduled` |
| **Cancel** | Order → `CANCELLED` | `order_cancelled` |
| **Refund** | Payment → `REFUNDED` | `refund_processed` |

> **Important Backend Note:**
> - `backend/app/api/v1/whatsapp.py` currently maps `COMPLETED` → `order_delivered`, which is **not** in the 12 Meta-approved templates above. Update or remove that mapping before sending outside the 24-hour WhatsApp session window.
> - `backend/app/api/v1/bakery.py` (`GET /orders` and `GET /orders/{id}`) currently returns only `id`, `order_number`, `order_status`, and `final_total`. It needs to be expanded to return customer details, items, fulfilment type, delivery address (Maps link), requested date/time, payment status, and timestamps.
> - Custom cake quote acceptance (`backend_client.py` `create_order_from_custom_cake`) should insert a real `Order` row so accepted custom cakes appear in this module.

---

## Module 3 — Customers

A clean, read-only directory automatically populated from WhatsApp orders.

- **Columns / Fields:**
  - Customer Name
  - WhatsApp Phone Number
  - Total Past Orders count
  - Total Spent (₹)
  - Last Order / Last Active Date
- **Search:** By customer name or phone number.
- **Customer Detail Drawer/Page (Optional Enhancement):** Click any customer to view their past order history and saved delivery links.

---

## Module 4 — Inquiries *(Custom Cake Quotes & Support Tickets)*

A single inbox for WhatsApp messages that require human review before becoming orders:
- **KPI Strip:** Open Inquiries, Custom Quotes Pending, Awaiting Customer Reply, Open Support Tickets.
- **Tabs & Filters:** `All` · `Custom Cake Quotes` · `Support Messages`, search by Request ID/name/phone, and status filter.
- **Custom Cake Quotes (`custom_cake_requests`):** Shows 1–3 reference photos & captions, weight, flavour, eggless preference, notes, pickup slot or Google Maps delivery link, and **`Send Quotation`** (mapped to `POST /api/v1/whatsapp/internal/quotation-created`) + **`Decline / Cannot Fulfill`**.
- **Support Tickets (`support_tickets`):** Shows full customer message, linked order jump link, internal admin note, **`Open in WhatsApp`** (`wa.me`), and **`Mark Resolved`** (with toggle to set `human_handoff = false` so the bot resumes).

---

## Module 5 — WhatsApp Logs & Templates

Visibility and recovery for every outbound WhatsApp template message sent by the bakery.

- **Delivery Log Table:**
  - **Template Name** (e.g., `order_confirmation`, `payment_received`)
  - **Recipient** (customer phone number / name)
  - **Delivery Status:** `sent` · `delivered` · `read` · `failed` *(updated in real time via Meta webhook status callbacks in `MessageProcessor`)*
  - **Timestamp** (created / sent time)
  - **Related Order ID** (when applicable)
- **Filters:** By delivery status (`sent`, `delivered`, `read`, `failed`), template name, and date.
- **Failed Message Recovery:**
  - **Resend** button on any row with status `failed` to retry sending that exact template payload to the customer via Meta WhatsApp Cloud API.
  - All outbound logs are already recorded in the `messages` table (`MessageLog` model, `direction = "outbound"`).

---

## Existing WhatsApp Bot Flows Feeding This Admin Panel

1. **Catalogue PDF & Code Ordering:** Customer taps *Place an Order* → *Browse from Catalogue* → receives `BakeBridge-Catalogue.pdf` → replies with cake code (e.g., `GK-01`) → selects weight (`500 GM` to `5 KG`, 500 g steps, proportional pricing).
2. **Fast Quantity Selection:** Buttons for **`1`** (adds immediately) or **`More`** (prompts for `2–50`).
3. **Delivery Location Sharing:** Native WhatsApp `location_request_message` button (plus Google Maps URL fallback) stored directly in `orders.delivery_address`.
4. **In-Chat Custom Cake Flow:** 1–3 reference photos (with captions saved) → weight list → flavour list → optional notes (`skip` allowed) → pickup/delivery location → `Submit Request` → stored as `QUOTE_PENDING` in `custom_cake_requests`.
5. **State & Edge-Case Protection:** Greetings (`Hi`/`Hello`), emojis, and stickers do not reset active order, tracking, or support flows. Only explicit `menu` / `restart` / `start` resets to the main menu.

---

## Security & Authentication Requirements

- Admin-only access backed by **Supabase Auth** (public signup disabled).
- **6-digit Email 2FA OTP** enforced on every login before accessing dashboard routes.
- Backend verifies Supabase JWTs and checks `admin_users` permissions on every protected route.
- RLS enabled and forced on all database tables; `anon`/`authenticated` roles revoked from backend tables.
- Private Supabase Storage (`custom-cake-images`) served only via backend-generated signed URLs.
- Internal WhatsApp notification endpoints protected with `X-Internal-API-Key`.
- Meta webhook endpoint must have `WHATSAPP_APP_SECRET` configured in Vercel for HMAC-SHA256 verification before production launch.

---

## Related Documentation

- Project Setup & Deployment: [README.md](README.md)
- Backend Environment Variables: [backend/.env.example](backend/.env.example)
- Frontend Environment Variables: [frontend/.env.example](frontend/.env.example)
