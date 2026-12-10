"""A stand-in for the command an app's flagsLive.database names, for apps that did not opt in: it keeps the SQL it is sent
(argv[1]) and answers, as psql -At does, the md5 of the token a `SELECT md5('<token>');` statement names, so the push's
confirmation is computed here, never echoed."""
import hashlib, re, sys

sql = sys.stdin.read()
with open(sys.argv[1], "a") as f:
    f.write(sql)
for token in re.findall(r"SELECT md5\('([^']*)'\);", sql):
    print(hashlib.md5(token.encode()).hexdigest())
