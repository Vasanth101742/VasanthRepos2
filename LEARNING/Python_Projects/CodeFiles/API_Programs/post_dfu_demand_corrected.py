"""Post DFU demand rows to a SOAP service in batches, with resume and error logging.

Examples:
  python post_dfu_demand.py --dry-run
  python post_dfu_demand.py --limit 10 --workers 1
  python post_dfu_demand.py
  python post_dfu_demand.py --xml-file data.xml

Configure credentials through environment variables; do not hard-code passwords.
"""

import argparse
import hashlib
import itertools
import logging
from logging.handlers import RotatingFileHandler
import os
import re
import sqlite3
import sys
import threading
import time
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor, wait, FIRST_COMPLETED
from decimal import Decimal

import pyodbc
import requests


# ---------------- CONFIGURATION ----------------

URL = os.getenv(
    "SOAP_URL",
    "https://edex.elgi.com:8443/c4ws/services/RegionWiseDFUDemand/ElgiNewTest",
)
USER = os.getenv("SOAP_USER", "")
PASSWORD = os.getenv("SOAP_PASSWORD", "")
SOAP_ACTION = os.getenv("SOAP_ACTION", "POST")
NAMESPACE = "http://www.infor.com/businessinterface/RegionWiseDFUDemand"

# Prefer setting SQL_CONN as an environment variable.
# Otherwise, the defaults below use Windows Authentication.
# SQL_CONN = os.getenv("SQL_CONN")
# if not SQL_CONN:
#     SQL_SERVER = os.getenv("SQL_SERVER", "YOUR_SERVER")
#     SQL_DATABASE = os.getenv("SQL_DATABASE", "Gi_LN")
#     SQL_DRIVER = os.getenv("SQL_DRIVER", "ODBC Driver 17 for SQL Server")
#     SQL_USER = os.getenv("SQL_USER", "")
#     SQL_PASSWORD = os.getenv("SQL_PASSWORD", "")

#     if SQL_USER:
#         SQL_CONN = (
#             f"DRIVER={{{SQL_DRIVER}}};"
#             f"SERVER={SQL_SERVER};"
#             f"DATABASE={SQL_DATABASE};"
#             f"UID={SQL_USER};"
#             f"PWD={SQL_PASSWORD};"
#             "TrustServerCertificate=yes;"
#         )
#     else:
#         SQL_CONN = (
#             f"DRIVER={{{SQL_DRIVER}}};"
#             f"SERVER={SQL_SERVER};"
#             f"DATABASE={SQL_DATABASE};"
#             "Trusted_Connection=yes;"
#             "TrustServerCertificate=yes;"
#         )



SQL_CONN = pyodbc.connect(
    'DRIVER={ODBC Driver 17 for SQL Server};'
    'SERVER=10.50.0.4;'
    'DATABASE=ELGi_SOP;'
    'UID=bisadmin;'
    'PWD=ElgiP0w3r@20#23;'
)

    

SQL_QUERY = """
SELECT
    COMPANY,
    Region,
    [Year],
    [Month],
    [IndiaTPL/Item],
    Vertical,
    DFUCode,
    StatisticalDemand,
    UnconstrainedDemand,
    ModeratedDemand,
    NetDemand,
    SupplyBasedAllocatedDemand,
    ProductionCapacity,
    FinalDemand,
    PlanYear,
    PlanMonth,
    SupplierName,
    UpdatedDate,
    UpdatedLogin,
    REFCNTD,
    REFCNTU
FROM dbo.RegionWiseDFUDemand_to_LN
ORDER BY
    COMPANY, PlanYear, PlanMonth, Region, DFUCode,
    Vertical, [Year], [Month], [IndiaTPL/Item]
"""

FIELDS = [
    "COMPANY",
    "Region",
    "Year",
    "Month",
    "IndiaTPL/Item",
    "Vertical",
    "DFUCode",
    "StatisticalDemand",
    "UnconstrainedDemand",
    "ModeratedDemand",
    "NetDemand",
    "SupplyBasedAllocatedDemand",
    "ProductionCapacity",
    "FinalDemand",
    "PlanYear",
    "PlanMonth",
    "SupplierName",
    "UpdatedDate",
    "UpdatedLogin",
    "REFCNTD",
    "REFCNTU",
]

SCIENTIFIC = re.compile(r"^-?\d\.\d+[eE][+-]\d+$")
local = threading.local()


# ------------------------------------------------


def clean(value):
    """Convert numeric scientific notation to plain text; preserve text codes."""
    if value is None:
        return None

    if isinstance(value, (float, Decimal)) or (
        isinstance(value, str) and SCIENTIFIC.match(value.strip())
    ):
        text_value = format(Decimal(str(value).strip()), "f")
        return (
            text_value.rstrip("0").rstrip(".")
            if "." in text_value
            else text_value
        )

    text_value = str(value).strip()
    return text_value or None

# ------------------------------------------------

def rows_from_sql():
    """Yield SQL Server rows as dictionaries and always close DB resources."""
    conn = None
    cur = None

    try:
        logging.info("Connecting to SQL Server...")
        # conn = pyodbc.connect(SQL_CONN, timeout=60)
        conn = SQL_CONN
        logging.info("SQL Server connection successful.")

        cur = conn.cursor()
        cur.execute(SQL_QUERY)

        names = [column[0] for column in cur.description]
        # print(names)

        while True:
            chunk = cur.fetchmany(500)
            if not chunk:
                break

            for row in chunk:
                # print(row)
                record = dict(zip(names, row))
                # logging.info("SQL Record: %s", record)
                yield record

    except pyodbc.Error:
        logging.exception("SQL Server query/connection failed.")
        raise

    finally:
        if cur is not None:
            cur.close()
        if conn is not None:
            conn.close()
        logging.info("SQL Server connection closed.")


# ------------------------------------------------

def rows_from_xml(path):
    """Read DFUDemand elements from an XML file in chunks."""
    buffer = ""

    with open(path, encoding="utf-8-sig") as xml_file:
        while True:
            data = xml_file.read(1 << 20)
            if not data:
                break

            buffer += data
            end = 0

            for match in re.finditer(
                r"<DFUDemand(?:\s[^>]*)?>.*?</DFUDemand\s*>",
                buffer,
                re.S,
            ):
                node = ET.fromstring(match.group())
                yield {
                    element.tag: element.text
                    for element in node.iter()
                    if len(element) == 0
                }
                end = match.end()

            buffer = buffer[end:]

    if buffer.strip():
        logging.warning(
            "Unprocessed trailing XML content remains. "
            "Check that all DFUDemand elements are properly closed."
        )

# ------------------------------------------------

# def build_envelope(rows):
#     soap_namespace = "http://schemas.xmlsoap.org/soap/envelope/"
#     ET.register_namespace("soapenv", soap_namespace)
#     ET.register_namespace("reg", NAMESPACE)

#     envelope = ET.Element(f"{{{soap_namespace}}}Envelope")
#     body = ET.SubElement(envelope, f"{{{soap_namespace}}}Body")
#     create = ET.SubElement(body, f"{{{NAMESPACE}}}Create")
#     area = ET.SubElement(
#         ET.SubElement(create, "CreateRequest"),
#         "DataArea",
#     )

#     # Confirm this nesting and namespaces against the service WSDL/sample XML.
#     parent = ET.SubElement(
#         ET.SubElement(area, "RegionWiseDFUDemand"),
#         "RegionWiseDFUDemand",
#     )

#     for row in rows:
#         record = ET.SubElement(parent, "DFUDemand")

#         for name in FIELDS:
#             value = clean(row.get(name))
#             if value is None:
#                 continue

#             # SQL column [IndiaTPL/Item] is represented as nested XML:
#             # <IndiaTPL><Item>...</Item></IndiaTPL>
#             if name == "IndiaTPL/Item":
#                 target = ET.SubElement(record, "IndiaTPL")
#                 ET.SubElement(target, "Item").text = value
#             else:
#                 ET.SubElement(record, name).text = value

#     return ET.tostring(
#         envelope,
#         encoding="utf-8",
#         xml_declaration=True,
#     )



# def build_envelope(rows):
#     soap_namespace = "http://schemas.xmlsoap.org/soap/envelope/"
#     reg_namespace = "http://www.infor.com/businessinterface/RegionWiseDFUDemand"

#     ET.register_namespace("soapenv", soap_namespace)
#     ET.register_namespace("reg", reg_namespace)

#     # SOAP Envelope
#     envelope = ET.Element(
#         f"{{{soap_namespace}}}Envelope"
#     )

#     # SOAP Body
#     body = ET.SubElement(
#         envelope,
#         f"{{{soap_namespace}}}Body"
#     )

#     # Create operation
#     create = ET.SubElement(
#         body,
#         f"{{{reg_namespace}}}Create"
#     )

#     # Request structure
#     create_request = ET.SubElement(
#         create,
#         "CreateRequest"
#     )

#     data_area = ET.SubElement(
#         create_request,
#         "DataArea"
#     )

#     # Fields expected by the Infor API
#     fields = [
#         "RequestType",
#         "Company",
#         "Region",
#         "Year",
#         "Month",
#         "Itemcode",
#         "Verticals",
#         "DFU",
#         "Statdemand",
#         "UnconstDemand",
#         "ModerDemand",
#         "NetDemand",
#         "AllocDemand",
#         "ProdCapacity",
#         "FinalDemand",
#         "PlanYear",
#         "PlanMonth",
#         "SupplierName",
#         "Login"
#     ]

#     # Create one RegionWiseDFUDemand per row
#     for row in rows:

#         record = ET.SubElement(
#             data_area,
#             "RegionWiseDFUDemand"
#         )

#         for name in fields:

#             value = clean(row.get(name))

#             if value is None:
#                 continue

#             ET.SubElement(
#                 record,
#                 name
#             ).text = str(value)

#     return ET.tostring(
#         envelope,
#         encoding="utf-8",
#         xml_declaration=True
#     )


def build_envelope(rows):

    soap_namespace = "http://schemas.xmlsoap.org/soap/envelope/"
    reg_namespace = "http://www.infor.com/businessinterface/RegionWiseDFUDemand"

    ET.register_namespace("soapenv", soap_namespace)
    ET.register_namespace("reg", reg_namespace)

    envelope = ET.Element(
        f"{{{soap_namespace}}}Envelope"
    )

    body = ET.SubElement(
        envelope,
        f"{{{soap_namespace}}}Body"
    )

    create = ET.SubElement(
        body,
        f"{{{reg_namespace}}}Create"
    )

    create_request = ET.SubElement(
        create,
        f"{{{reg_namespace}}}CreateRequest"
    )

    data_area = ET.SubElement(
        create_request,
        f"{{{reg_namespace}}}DataArea"
    )

    request_type = ET.SubElement(
        data_area,
        f"{{{reg_namespace}}}RequestType"
    )
    request_type.text = "POST"

    fields = [
        "Company",
        "Region",
        "Year",
        "Month",
        "Itemcode",
        "Verticals",
        "DFU",
        "Statdemand",
        "UnconstDemand",
        "ModerDemand",
        "NetDemand",
        "AllocDemand",
        "ProdCapacity",
        "FinalDemand",
        "PlanYear",
        "PlanMonth",
        "SupplierName",
        "Login"
    ]

    for row in rows:

        record = ET.SubElement(
            data_area,
            f"{{{reg_namespace}}}RegionWiseDFUDemand"
        )

        for name in fields:

            value = clean(row.get(name))

            # RequestType is mandatory
            if name == "RequestType" and value is None:
                value = "POST"

            if value is None:
                continue

            ET.SubElement(
                record,
                f"{{{reg_namespace}}}{name}"
            ).text = str(value)

    return ET.tostring(
        envelope,
        encoding="utf-8",
        xml_declaration=True
    )

# ------------------------------------------------

def send(payload, timeout, retries):
    """Return status and detail: OK, FAILED, or UNKNOWN."""
    if not hasattr(local, "session"):
        local.session = requests.Session()
        if USER:
            local.session.auth = (USER, PASSWORD)

    headers = {
        "Content-Type": "text/xml; charset=utf-8",
        "SOAPAction": f'"{SOAP_ACTION}"',
    }

    status = "FAILED"
    detail = "Request was not completed."

    for attempt in range(1, retries + 1):
        try:
            response = local.session.post(
                URL,
                data=payload,
                headers=headers,
                timeout=(15, timeout),
            )
        except requests.exceptions.ConnectTimeout as exc:
            status = "FAILED"
            detail = f"Connection timeout: {exc}"
        except requests.exceptions.RequestException as exc:
            # The server may have processed the request before the connection failed.
            return "UNKNOWN", f"No usable response: {exc}"
        else:
            fault = re.search(
                r"<(?:[\w.-]+:)?Fault[\s>]",
                response.text,
            )

            if response.ok and not fault and "Envelope" in response.text:
                return "OK", response.text[:2000]

            detail = f"HTTP {response.status_code}: {response.text[:2000]}"

            if response.status_code in (429, 503):
                status = "FAILED"
            elif fault or 400 <= response.status_code < 500:
                return "FAILED", detail
            else:
                return "UNKNOWN", detail

        if attempt < retries:
            time.sleep(2 ** attempt)

    return status, detail

# ------------------------------------------------

def batches(rows, size):
    iterator = iter(rows)

    while True:
        chunk = list(itertools.islice(iterator, size))
        if not chunk:
            return
        yield chunk

# ------------------------------------------------

def main():
    
    # Step 1: Parse command-line arguments and configure logging
    
    parser = argparse.ArgumentParser()
    parser.add_argument("--xml-file")
    parser.add_argument("--batch-size", type=int, default=500)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--timeout", type=int, default=300)
    parser.add_argument("--retries", type=int, default=4)
    parser.add_argument("--limit", type=int, default=1000,
                        help="Send only the first 10 rows")
    parser.add_argument("--max-failures",
                        type=int,
                        default=20,
                        help="Stop after this many failed/unknown batches",
                        )
    parser.add_argument("--resend-unknown",
                        action="store_true",
                        help="Only use after checking whether the target system saved the batch",
                        )
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if args.batch_size < 1 or args.workers < 1 or args.retries < 1:
        parser.error("--batch-size, --workers, and --retries must be positive")
    if args.limit is not None and args.limit < 1:
        parser.error("--limit must be azero or positive")

    #Step 2: Configure logging

    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s",
        handlers=[
            logging.StreamHandler(),
            # logging.FileHandler("post.log", encoding="utf-8"),
            RotatingFileHandler("post.log",maxBytes=10 * 1024 * 1024,            
			                     backupCount=5,
				                 encoding="utf-8"
				                ),
            ],
    )


    #Step 3: Read rows from XML or SQL source
    
    rows = rows_from_xml(args.xml_file) if args.xml_file else rows_from_sql()
    # print(args.limit)
    
    if args.limit:
        rows = itertools.islice(rows, args.limit)
        # print(list(rows))

        

    if args.dry_run:
        first_batch = next(batches(rows, args.batch_size), None)
        print("First batch:", first_batch)
        print("Number of rows in first batch:", len(first_batch))


        if not first_batch:
            sys.exit("No rows found.")

        with open("sample_request.xml", "wb") as xml_file:
            xml_file.write(build_envelope(first_batch))

        logging.info(
            "Wrote sample_request.xml with %d rows; no SOAP request was sent.",
            len(first_batch),
        )
        return

    
    #Step 4: Connect to SQLite database and create checkpoint table if it doesn't exist
    db = sqlite3.connect("checkpoint.db")
    db.execute(
        """
        CREATE TABLE IF NOT EXISTS batch (
            hash TEXT PRIMARY KEY,
            no INT,
            rows INT,
            status TEXT,
            detail TEXT,
            updated TEXT
        )
        """
    )
    db.commit()

    
    #Step 5: Create directory for failed batches
    os.makedirs("failed", exist_ok=True)

    totals = {"OK": 0, "FAILED": 0, "UNKNOWN": 0, "SKIPPED": 0}
    pending = {}
    bad = 0


    #Step 6: Define functions for recording and collecting batch results

    def record(batch_hash, number, count, status, detail):
        db.execute(
            """
            INSERT OR REPLACE INTO batch
            VALUES (?, ?, ?, ?, ?, datetime('now'))
            """,
            (batch_hash, number, count, status, detail),
        )
        db.commit()

    def collect(completed):
        nonlocal bad

        for future in completed:
            batch_hash, number, count, payload = pending.pop(future)
            status, detail = future.result()

            record(batch_hash, number, count, status, detail)
            totals[status] += count

            if status == "OK":
                logging.info(
                    "Batch %d OK (%d rows; %d successful rows total)",
                    number,
                    count,
                    totals["OK"],
                )
            else:
                bad += 1
                failed_path = os.path.join(
                    "failed",
                    f"batch_{number:06d}.xml",
                )
                with open(failed_path, "wb") as failed_file:
                    failed_file.write(payload)

                logging.error(
                    "Batch %d %s: %s",
                    number,
                    status,
                    detail[:500],
                )


    #Step 7: Process batches using ThreadPoolExecutor
    try:
        with ThreadPoolExecutor(max_workers=args.workers) as pool:
            for number, chunk in enumerate(
                batches(rows, args.batch_size),
                1,
            ):
                payload = build_envelope(chunk)
                batch_hash = hashlib.sha256(payload).hexdigest()

                old = db.execute(
                    "SELECT status FROM batch WHERE hash = ?",
                    (batch_hash,),
                ).fetchone()

                if old and (
                    old[0] == "OK"
                    or (
                        old[0] in ("UNKNOWN", "SENDING")
                        and not args.resend_unknown
                    )
                ):
                    totals["SKIPPED"] += len(chunk)
                    continue

                while len(pending) >= args.workers:
                    completed = wait(
                        pending,
                        return_when=FIRST_COMPLETED,
                    ).done
                    collect(completed)

                if bad >= args.max_failures:
                    logging.error("Maximum failed/unknown batches reached; stopping.")
                    break

                record(batch_hash, number, len(chunk), "SENDING", "")
                future = pool.submit(
                    send,
                    payload,
                    args.timeout,
                    args.retries,
                )
                pending[future] = (
                    batch_hash,
                    number,
                    len(chunk),
                    payload,
                )

            while pending:
                completed = wait(
                    pending,
                    return_when=FIRST_COMPLETED,
                ).done
                collect(completed)

        logging.info("Finished. Rows by result: %s", totals)

        held = db.execute(
            """
            SELECT COUNT(*)
            FROM batch
            WHERE status IN ('UNKNOWN', 'SENDING')
            """
        ).fetchone()[0]

        if held:
            logging.warning(
                "%d batch(es) have unknown outcome. Check the target "
                "before using --resend-unknown.",
                held,
            )

        sys.exit(1 if bad or held else 0)

    finally:
        db.close()


if __name__ == "__main__":
    main()
