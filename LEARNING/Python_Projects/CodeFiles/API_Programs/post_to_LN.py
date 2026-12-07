"""Post DFU demand rows to a SOAP service in batches, with resume and error logging.

  python post_dfu_demand.py --dry-run                 build first batch, send nothing
  python post_dfu_demand.py --limit 10 --workers 1    pilot run
  python post_dfu_demand.py                           full run (re-run to resume)
  python post_dfu_demand.py --xml-file data.xml       read <DFUDemand> blocks from a file
"""
import argparse, hashlib, itertools, logging, os, re, sqlite3, sys, threading, time
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor, wait, FIRST_COMPLETED
from decimal import Decimal
import requests
import pyodbc
# ---------------- EDIT THESE ----------------
URL = os.getenv("SOAP_URL", "https://your-server/your-service-endpoint")
USER = os.getenv("SOAP_USER", "")
PASSWORD = os.getenv("SOAP_PASSWORD", "")          # never hard-code the password
SOAP_ACTION = os.getenv("SOAP_ACTION", "")         # from the WSDL (soapAction)
NAMESPACE = "http://www.infor.com/businessinterface/OBJECTNAME"   # replace OBJECTNAME
SQL_CONN = os.getenv("SQL_CONN", "Driver={ODBC Driver 17 for SQL Server};"
                     "Server=YOURSERVER;Database=YOURDB;Trusted_Connection=yes;")
# Use a frozen staging table and a unique, stable ORDER BY, so that re-runs build the same batches.
SQL_QUERY = """SELECT COMPANY, Region, [Year], [Month], Item, Vertical, DFUCode,
       StatisticalDemand, UnconstrainedDemand, PlanYear, PlanMonth
FROM dbo.DFUDemand_Staging
ORDER BY COMPANY, PlanYear, PlanMonth, Region, DFUCode, Vertical, [Year], [Month]"""
# --------------------------------------------

# ---------------- EDITED ----------------
URL = os.getenv("SOAP_URL", "https://edex.elgi.com:8443/c4ws/services/RegionWiseDFUDemand/ElgiNewTest")
USER = os.getenv("SOAP_USER", "")
PASSWORD = os.getenv("SOAP_PASSWORD", "")          # never hard-code the password
SOAP_ACTION = os.getenv("SOAP_ACTION", "POST")         # from the WSDL (soapAction)
NAMESPACE = "http://www.infor.com/businessinterface/RegionWiseDFUDemand"   # replace OBJECTNAME
# SQL_CONN = os.getenv(
#     "SQL_CONN",
#     "DRIVER={ODBC Driver 17 for SQL Server};"
#     "SERVER=10.50.0.4;"
#     "DATABASE=ELGi_LN;"
#     f"UID={os.getenv('SQL_USER', '')};"
#     f"PWD={os.getenv('SQL_PASSWORD', '')};",
# )


print("Connecting to SQL Server...")

conn = pyodbc.connect(
    'DRIVER={ODBC Driver 17 for SQL Server};'
    'SERVER=10.50.0.4;'
    'DATABASE=ELGi_LN;'
    'UID=bisadmin;'
    'PWD=ElgiP0w3r@20#23;'
)

print("SQL Connection Successful")

    
# Use a frozen staging table and a unique, stable ORDER BY, so that re-runs build the same batches.
SQL_QUERY = """select COMPANY,Region,[Year],[Month],[IndiaTPL/Item],Vertical,DFUCode,
StatisticalDemand,UnconstrainedDemand,ModeratedDemand,NetDemand,
SupplyBasedAllocatedDemand,ProductionCapacity,FinalDemand,PlanYear,
PlanMonth,SupplierName,
UpdatedDate,UpdatedLogin,REFCNTD,REFCNTU 
from RegionWiseDFUDemand_to_LN
"""
# --------------------------------------------




FIELDS = ["COMPANY", "Region", "Year", "Month", "IndiaTPL/Item", "Vertical", "DFUCode",
          "StatisticalDemand", "UnconstrainedDemand", "ModeratedDemand", "NetDemand",
          "SupplyBasedAllocatedDemand", "ProductionCapacity", "FinalDemand", "PlanYear",
          "PlanMonth", "SupplierName", "UpdatedDate", "UpdatedLogin", "REFCNTD", "REFCNTU"]
SCIENTIFIC = re.compile(r"^-?\d\.\d+[eE][+-]\d+$")
local = threading.local()

def clean(value):
    """1.100000000000000e+001 -> 11. Text such as item codes is left unchanged."""
    if value is None:
        return None
    if isinstance(value, (float, Decimal)) or (isinstance(value, str) and SCIENTIFIC.match(value.strip())):
        text = format(Decimal(str(value).strip()), "f")
        return text.rstrip("0").rstrip(".") if "." in text else text
    text = str(value).strip()
    return text or None

def rows_from_sql():
    
    conn = SQL_CONN
    try:
        cur = conn.cursor()
        cur.execute(SQL_QUERY)
        names = [c[0] for c in cur.description]
        while True:
            chunk = cur.fetchmany(5000)
            if not chunk:
                break
            for r in chunk:
                yield dict(zip(names, r))
    finally:
        cur.close()
        conn.close()

def rows_from_xml(path):
    buf = ""
    with open(path, encoding="utf-8-sig") as f:      # change encoding for UTF-16 exports
        while True:
            data = f.read(1 << 20)
            if not data:
                break
            buf += data
            end = 0
            for m in re.finditer(r"<DFUDemand>.*?</DFUDemand>", buf, re.S):
                node = ET.fromstring(m.group())
                yield {e.tag: e.text for e in node.iter() if len(e) == 0}
                end = m.end()
            buf = buf[end:]

def build_envelope(rows):
    soap = "http://schemas.xmlsoap.org/soap/envelope/"
    ET.register_namespace("soapenv", soap)
    ET.register_namespace("reg", NAMESPACE)
    env = ET.Element(f"{{{soap}}}Envelope")
    body = ET.SubElement(env, f"{{{soap}}}Body")
    create = ET.SubElement(body, f"{{{NAMESPACE}}}Create")
    area = ET.SubElement(ET.SubElement(create, "CreateRequest"), "DataArea")
    # Same nesting as your sample. Confirm it against the WSDL.
    parent = ET.SubElement(ET.SubElement(area, "RegionWiseDFUDemand"), "RegionWiseDFUDemand")
    for row in rows:
        rec = ET.SubElement(parent, "DFUDemand")
        for name in FIELDS:
            value = clean(row.get(name))
            if value is None:
                continue                              # omit empty fields, as in the sample
            target = ET.SubElement(rec, "IndiaTPL") if name == "Item" else rec
            ET.SubElement(target, name).text = value
    return ET.tostring(env, encoding="utf-8", xml_declaration=True)

def send(payload, timeout, retries):
    """Return (status, detail). status: OK, FAILED (safe to resend) or UNKNOWN (check target first)."""
    if not hasattr(local, "session"):
        local.session = requests.Session()
        if USER:
            local.session.auth = (USER, PASSWORD)    # Basic auth; change if the service differs
    headers = {"Content-Type": "text/xml; charset=utf-8", "SOAPAction": f'"{SOAP_ACTION}"'}
    for attempt in range(1, retries + 1):
        try:
            r = local.session.post(URL, data=payload, headers=headers, timeout=(15, timeout))
        except requests.exceptions.ConnectTimeout as e:
            status, detail = "FAILED", f"connect timeout: {e}"
        except requests.exceptions.RequestException as e:
            return "UNKNOWN", f"no usable response: {e}"   # server may have saved the data
        else:
            fault = re.search(r"<(?:[\w-]+:)?Fault[\s>]", r.text)
            if r.ok and not fault and "Envelope" in r.text:
                return "OK", r.text[:2000]
            detail = f"HTTP {r.status_code}: {r.text[:2000]}"
            if r.status_code in (429, 503):
                status = "FAILED"                    # server busy: retry
            elif fault or 400 <= r.status_code < 500:
                return "FAILED", detail              # data/config error: retrying will not help
            else:
                return "UNKNOWN", detail
        if attempt < retries:
            time.sleep(2 ** attempt)
    return status, detail

def batches(rows, size):
    it = iter(rows)
    while True:
        chunk = list(itertools.islice(it, size))
        if not chunk:
            return
        yield chunk

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--xml-file")
    p.add_argument("--batch-size", type=int, default=500)
    p.add_argument("--workers", type=int, default=4)
    p.add_argument("--timeout", type=int, default=300)
    p.add_argument("--retries", type=int, default=4)
    p.add_argument("--limit", type=int, help="send only the first N rows")
    p.add_argument("--max-failures", type=int, default=20, help="stop after this many bad batches")
    p.add_argument("--resend-unknown", action="store_true", help="only after checking the target system")
    p.add_argument("--dry-run", action="store_true")
    a = p.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s",
                        handlers=[logging.StreamHandler(), logging.FileHandler("post.log")])
    rows = rows_from_xml(a.xml_file) if a.xml_file else rows_from_sql()
    if a.limit:
        rows = itertools.islice(rows, a.limit)
    if a.dry_run:
        first = next(batches(rows, a.batch_size), None)
        if not first:
            sys.exit("No rows found")
        with open("sample_request.xml", "wb") as f:
            f.write(build_envelope(first))
        logging.info("Wrote sample_request.xml with %d rows", len(first))
        return

    db = sqlite3.connect("checkpoint.db")
    db.execute("CREATE TABLE IF NOT EXISTS batch(hash TEXT PRIMARY KEY, no INT, rows INT, "
               "status TEXT, detail TEXT, updated TEXT)")
    os.makedirs("failed", exist_ok=True)
    totals = {"OK": 0, "FAILED": 0, "UNKNOWN": 0, "SKIPPED": 0}
    pending, bad = {}, 0

    def record(h, no, count, status, detail):
        db.execute("INSERT OR REPLACE INTO batch VALUES(?,?,?,?,?,datetime('now'))",
                   (h, no, count, status, detail))
        db.commit()

    def collect(done):
        nonlocal bad
        for fut in done:
            h, no, count, payload = pending.pop(fut)
            status, detail = fut.result()
            record(h, no, count, status, detail)
            totals[status] += count
            if status == "OK":
                logging.info("batch %d OK (%d rows, %d total)", no, count, totals["OK"])
            else:
                bad += 1
                with open(f"failed/batch_{no:06d}.xml", "wb") as f:
                    f.write(payload)
                logging.error("batch %d %s: %s", no, status, detail[:500])

    with ThreadPoolExecutor(a.workers) as pool:
        for no, chunk in enumerate(batches(rows, a.batch_size), 1):
            payload = build_envelope(chunk)
            h = hashlib.sha256(payload).hexdigest()
            old = db.execute("SELECT status FROM batch WHERE hash=?", (h,)).fetchone()
            # SENDING means the script stopped mid-request, so the outcome is unknown.
            if old and (old[0] == "OK" or (old[0] in ("UNKNOWN", "SENDING") and not a.resend_unknown)):
                totals["SKIPPED"] += len(chunk)
                continue
            while len(pending) >= a.workers:
                collect(wait(pending, return_when=FIRST_COMPLETED).done)
            if bad >= a.max_failures:
                logging.error("Too many bad batches, stopping")
                break
            record(h, no, len(chunk), "SENDING", "")
            pending[pool.submit(send, payload, a.timeout, a.retries)] = (h, no, len(chunk), payload)
        while pending:
            collect(wait(pending, return_when=FIRST_COMPLETED).done)
    logging.info("Finished. Rows by result: %s", totals)
    held = db.execute("SELECT COUNT(*) FROM batch WHERE status IN ('UNKNOWN','SENDING')").fetchone()[0]
    if held:
        logging.warning("%d batch(es) have unknown outcome. Check the target before --resend-unknown.", held)
    sys.exit(1 if bad or held else 0)

if __name__ == "__main__":
    main()