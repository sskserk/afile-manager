# 047: a real SMB server for development and the network test suite. Test/dev only; never part of the app.
FROM alpine:3.24.4
RUN apk add --no-cache samba-server samba-common-tools
COPY entrypoint.sh /entrypoint.sh
RUN chmod 0755 /entrypoint.sh
EXPOSE 445
ENTRYPOINT ["/entrypoint.sh"]
