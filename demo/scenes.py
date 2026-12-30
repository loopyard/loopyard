"""
The made-up work the demo plays: one scene for each folder an agent is in,
and in a scene one turn for each message the agent is sent. A step is

  ("say", text)                         what Claude says
  ("tool", name, input, result)         a tool and what came back; a result of
                                        None leaves it running and the turn open
  ("serve", port, folder)               a real web server, left running
  ("port", port, name)                  that port, registered with Loopyard
  ("inside", description, prompt, [said])   a sub-agent, left working
  ("several", [sub-agent])              many at once, each a dict: name, does,
                                        by (another's name, None for the agent
                                        itself), start and end in seconds (no
                                        end: left working), type, tools, tokens,
                                        and fails when it did not manage
  ("ask", questions)                    a question, left waiting for an answer
  ("decide", tool, arguments)           do_action or confirm, left waiting for
                                        the person to approve

Everything here is invented: the company, the code, the figures.
"""

MODELS = [
    {"value": "default", "resolvedModel": "claude-sonnet-5-5",
     "displayName": "Default (recommended)", "description": "Sonnet 5.5"},
    {"value": "opus", "resolvedModel": "claude-opus-5-5",
     "displayName": "Opus", "description": "Opus 5.5"},
    {"value": "haiku", "resolvedModel": "claude-haiku-5-5",
     "displayName": "Haiku", "description": "Haiku 5.5"},
]

# Moves check the shape of a token before asking the stand-in to use it.
# These invented credentials and weekly usage figures are only for the demo.
DEMO_ACCOUNTS = [
    ("acctwork01", "Work", "sk-ant-demo-work-" + "x" * 40, 0.62),
    ("acctpers01", "Personal", "sk-ant-demo-personal-" + "x" * 40, 0.18),
]
USED = {token: used for _, _, token, used in DEMO_ACCOUNTS}

DEFAULT = {"turns": [{"steps": [("say", "Done.")], "cost": 0.05}]}

SCENES = {
    "storefront": {
        "model": "claude-opus-5-5",
        "turns": [
            {
                "context": 68000, "cost": 1.84, "tokens": 21400,
                "steps": [
                    ("say", "I'll start from the total and work back to where the coupon and the shipping rule meet."),
                    ("tool", "Grep", {"pattern": "free_shipping", "path": "lib/storefront"},
                     "lib/storefront/cart/totals.ex:41:    |> apply_free_shipping(cart)\n"
                     "lib/storefront/cart/shipping.ex:12:  def free_shipping?(%Cart{subtotal: subtotal}) do\n"
                     "lib/storefront/cart/shipping.ex:13:    Decimal.compare(subtotal, @free_shipping_over) != :lt"),
                    ("tool", "Read", {"file_path": "lib/storefront/cart/totals.ex"},
                     "defmodule Storefront.Cart.Totals do\n  ...\nend"),
                    ("say", "Found it. Free shipping is decided on the subtotal **before** the coupon comes off, "
                            "so a $52 cart with a $10 coupon still ships free at $42. The threshold is $50."),
                    ("tool", "Edit", {
                        "file_path": "lib/storefront/cart/shipping.ex",
                        "old_string": "  def free_shipping?(%Cart{subtotal: subtotal}) do\n"
                                      "    Decimal.compare(subtotal, @free_shipping_over) != :lt",
                        "new_string": "  def free_shipping?(%Cart{} = cart) do\n"
                                      "    cart\n"
                                      "    |> Totals.after_discounts()\n"
                                      "    |> Decimal.compare(@free_shipping_over) != :lt"},
                     "The file lib/storefront/cart/shipping.ex has been updated."),
                    ("tool", "Bash", {"command": "mix test test/storefront/cart",
                                      "description": "Run the cart tests"},
                     "Running ExUnit with seed: 481516, max_cases: 20\n\n"
                     "..........................................\n"
                     "Finished in 0.8 seconds (0.8s async, 0.0s sync)\n"
                     "42 tests, 0 failures"),
                    ("say", "Fixed. Free shipping now looks at what the customer pays after discounts.\n\n"
                            "- **Cause:** `free_shipping?/1` compared the subtotal before the coupon.\n"
                            "- **Change:** one function in `lib/storefront/cart/shipping.ex`, plus a test "
                            "for a coupon that takes a cart under the threshold.\n"
                            "- **Checked:** the 42 cart tests pass. I have not run the rest of the suite."),
                ],
            },
            {
                "context": 96000,
                "steps": [
                    ("say", "Running the whole suite now. Anything the change broke, I'll fix as it shows up."),
                    ("tool", "Bash", {"command": "mix test", "description": "Run the whole suite"}, None),
                ],
            },
        ],
    },
    "docs": {
        "turns": [
            {
                "context": 31000, "cost": 0.37, "tokens": 6100,
                "steps": [
                    ("tool", "Bash", {"command": "mix docs", "description": "Build the API docs"},
                     "Generating docs...\nView \"html\" docs at \"site/index.html\"\n"
                     "View \"epub\" docs at \"site/storefront.epub\""),
                    ("serve", 8000, "site"),
                    ("port", 8000, "API docs"),
                    ("say", "The docs are built and served from this folder on port 8000, and I've given "
                            "that port to Loopyard, so the address above opens them from your phone.\n\n"
                            "The orders endpoints are the ones that changed most: `POST /orders` now takes "
                            "an idempotency key, and `GET /orders/:id` includes the refund history."),
                ],
            },
        ],
    },
    "ios": {
        "turns": [
            {
                "context": 44000,
                "steps": [
                    ("say", "The orders list is a `List` inside a `NavigationStack`, so pull to refresh is "
                            "one modifier. One thing to settle first."),
                    ("tool", "Read", {"file_path": "Storefront/Orders/OrdersView.swift"},
                     "struct OrdersView: View {\n  ...\n}"),
                    ("ask", [{
                        "question": "When the refresh fails with no connection, what should the list do?",
                        "header": "Offline",
                        "multiSelect": False,
                        "options": [
                            {"label": "Keep the old orders",
                             "description": "Leave what is on screen and show a small banner saying it could not refresh."},
                            {"label": "Show an error screen",
                             "description": "Replace the list with a message and a Try again button."},
                        ]}]),
                ],
            },
        ],
    },
    "infra": {
        "model": "claude-opus-5-5",
        "turns": [
            {
                "context": 52000,
                "steps": [
                    ("say", "Postgres 16 to 17 is mostly a question of extensions. I'll have a sub-agent "
                            "check every one we load while I read the release notes for what changes in "
                            "replication."),
                    ("tool", "Bash", {"command": "psql -Atc 'select extname, extversion from pg_extension'",
                                      "description": "List the extensions in use"},
                     "plpgsql|1.0\npg_stat_statements|1.10\npgcrypto|1.3\npg_trgm|1.6\npostgis|3.4.2\nvector|0.7.0"),
                    ("inside", "Check each extension against Postgres 17",
                     "For each of pg_stat_statements, pgcrypto, pg_trgm, postgis 3.4.2 and vector 0.7.0, "
                     "find the first release that supports Postgres 17 and whether it needs a dump and restore.",
                     ["pg_stat_statements, pgcrypto and pg_trgm ship with Postgres, so they move with it.",
                      "postgis 3.4.2 does not build against 17. Checking which 3.5 release does."]),
                ],
            },
            {
                "context": 61000,
                "steps": [
                    ("say", "Five things have to be true before we move. I'll have a sub-agent look into each, "
                            "all at once, and put the plan together from what they find."),
                    ("several", [
                        {"name": "Check each extension against Postgres 17", "by": None, "start": 0, "end": 26,
                         "type": "general-purpose", "tools": 31, "tokens": 48200,
                         "does": "Reading the PostGIS 3.5 release notes"},
                        {"name": "Find which PostGIS builds on 17", "by": "Check each extension against Postgres 17",
                         "start": 6, "end": 19, "type": "Explore", "tools": 12, "tokens": 18400,
                         "does": "Running make check in postgis-3.5.1"},
                        {"name": "Time a dump and restore of a copy", "by": None, "start": 3,
                         "type": "general-purpose", "tools": 14, "tokens": 22900,
                         "does": "Running pg_restore -j 8 on the staging copy"},
                        {"name": "Restore with eight workers", "by": "Time a dump and restore of a copy",
                         "start": 15, "type": "general-purpose", "tools": 6, "tokens": 9100,
                         "does": "Restoring orders, 41 of 118 tables"},
                        {"name": "Find queries whose plans change", "by": None, "start": 4,
                         "type": "Explore", "tools": 57, "tokens": 121800,
                         "does": "Comparing plans for lib/reports/revenue.sql"},
                        {"name": "Try logical replication from 16 to 17", "by": None, "start": 5, "end": 17,
                         "type": "general-purpose", "tools": 22, "tokens": 35600, "fails": True,
                         "does": "Creating a publication for all tables"},
                        {"name": "Read what changed in 17 for backups", "by": None, "start": 21,
                         "type": "Explore", "tools": 4, "tokens": 7200,
                         "does": "Reading the pg_basebackup page"},
                    ]),
                ],
            },
        ],
    },
    "billing": {
        "turns": [
            {
                "context": 38000, "cost": 0.92, "tokens": 11800,
                "steps": [
                    ("tool", "Grep", {"pattern": "prorate", "path": "lib/billing"},
                     "lib/billing/invoices/lines.ex:58:    |> prorate(plan, period)\n"
                     "lib/billing/invoices/lines.ex:71:    |> prorate(addon, period)"),
                    ("say", "Acme upgraded on March 12. The new plan was prorated from the 12th, and so was "
                            "the old one, so eleven days were charged twice: that is the $40.\n\n"
                            "I made the old plan stop the day before the upgrade and added a test for a "
                            "mid-month change. The invoice tests pass."),
                    ("decide", "confirm", {
                        "what": "Deploy the invoice fix to production",
                        "why": "Acme's next invoice runs tonight at midnight."}),
                ],
            },
            {
                "context": 61000,
                "steps": [
                    ("say", "There is no order list in this project, so I'll look for what you might mean. "
                            "The nearest thing is the invoice list in the customer portal."),
                    ("tool", "Read", {"file_path": "lib/billing_web/live/invoice_list_live.ex"},
                     "defmodule BillingWeb.InvoiceListLive do\n  ...\nend"),
                    ("tool", "Grep", {"pattern": "refresh", "path": "lib/billing_web"}, None),
                ],
            },
        ],
    },
    "flaky": {
        "turns": [
            {
                "context": 27000, "cost": 0.61, "tokens": 8800,
                "steps": [
                    ("tool", "Bash", {"command": "for i in $(seq 20); do mix test test/storefront/search_test.exs --seed $i; done | grep -c failure",
                                      "description": "Run the search test with twenty seeds"},
                     "3"),
                    ("say", "It fails 3 times in 20, always when `reindex/0` from another test is still "
                            "running. The search test reads the index before the reindex has finished.\n\n"
                            "I made the test wait for the reindex it starts, instead of sleeping 100 ms. "
                            "Twenty seeds, twenty passes."),
                ],
            },
        ],
    },
}
