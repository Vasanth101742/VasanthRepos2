# import argparse
# parser = argparse.ArgumentParser()
# parser.add_argument("--name", help="Enter your name")
# args = parser.parse_args()
# print("Hello", args.name)

# if not args.name or len(args.name) < 1:
#         parser.error("--name must be provided and non-empty")



import sqlite3
db = sqlite3.connect("checkpoint.db")
# cursor = db.execute("delete from batch ")
cursor = db.execute("SELECT * FROM batch ")

for row in cursor.fetchall():
    print(row)

db.close()