# Activate tethermessenger.io

The iOS app expects exactly `https://tethermessenger.io/m#<packet>`. The packet is in the fragment, which the browser omits from the HTTP request. The messaging app still receives the entire link. Use an unmodified link without redirectors or click tracking.

## 1. Confirm the signing identity

The Xcode target uses team 5TQT4KPRU7, bundle ID org.tether.app and automatic signing. Check that your signed app has application identifier 5TQT4KPRU7.org.tether.app. If the App ID prefix differs, change the identifier in the association file and check script. Enable Associated Domains for that App ID in your Apple developer account. In Xcode, check that your signing profile includes the capability and that Signing & Capabilities lists `applinks:tethermessenger.io`. The project sets the entitlements file in Debug and Release.

## 2. Host three files

Serve only the contents of the public folder from your HTTPS origin. Include the hidden .well-known folder. Do not upload the project, a real message or any QR setup. Leave other pages at the domain untouched.

| Public path | File inside public | HTTP Content-Type |
| --- | --- | --- |
| /.well-known/apple-app-site-association | .well-known/apple-app-site-association | application/json |
| /m | m | text/html; charset=utf-8 |
| /tether-message.png | tether-message.png | image/png |

All three should return HTTP 200 directly. The first two filenames have no extension. Serve /m as a file with no trailing slash. Exclude these paths from login, redirects, URL normalization, analytics, script injection and generic website rewrites. If your existing association file supports other apps, merge this entry into applinks.details and retain the existing entries.

For a private S3 origin behind CloudFront, allow CloudFront origin access and public HTTPS reads through the distribution. The example below uploads only the three specified objects. Run from the Hosting folder only after verifying the target and merging any existing association rules. These commands replace the same keys.

~~~sh
BUCKET=your-existing-origin-bucket
aws s3 cp public/.well-known/apple-app-site-association "s3://$BUCKET/.well-known/apple-app-site-association" --content-type application/json --cache-control 'public,max-age=300'
aws s3 cp public/m "s3://$BUCKET/m" --content-type 'text/html; charset=utf-8' --cache-control 'public,max-age=300'
aws s3 cp public/tether-message.png "s3://$BUCKET/tether-message.png" --content-type image/png
~~~

If the distribution caches old objects or errors, invalidate those three paths. Check the public responses with `sh check-domain.sh`. The script uses curl and Python 3. It does not change remote files or send encrypted links.

## 3. Verify on physical devices

1. Host the files first. Install a freshly signed build on two iPhones. Apple caches the domain association and changes can take time to propagate. Long-press https://tethermessenger.io/m in Notes to check for Open in Tether. This bare test URL has no message and the app should reject it.
2. Use two existing v3 partners or pair the phones by QR. Unlock a Tether, compose a sample, and tap Messages. Choose the paired person. Cancel once. Check that Sent is unchanged. Then send the unedited link and verify that exactly one item appears under Sent.
3. Tap the link on the other phone while Tether is closed. Unlock the correct Tether. Check the sender label, message creation time and local import time. Reopen the same link and check for a single row under Received. Close the session and reopen the app to check persistence.
4. To exercise RCS, use a carrier-supported conversation that Messages identifies as RCS. The system controls transport. For an RCS round trip through an Android phone without a Tether client, forward the full test link unchanged to the paired second iPhone. This checks link preservation only.
5. If a browser opens instead, copy the full original link, choose Open Tether link on the app home screen and paste it. This also works without deploying the site. In Simulator, tap the link button and verify that one Link Copied row appears in both Default and Sent.
6. Run the TetherTests target in Xcode. The device-only composer adapter and SwiftUI need Apple frameworks. Direct uploads of fallback assets cannot verify signing, carrier routing, or Messages previews.

## Reference

- [Apple associated domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains)
- [Universal Link troubleshooting](https://developer.apple.com/documentation/technotes/tn3155-debugging-universal-links)
- [Messages previews](https://developer.apple.com/documentation/technotes/tn3156-create-rich-previews-for-messages)
- [Message composer results](https://developer.apple.com/documentation/messageui/messagecomposeresult)
