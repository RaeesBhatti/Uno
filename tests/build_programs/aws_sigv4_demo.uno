// AWS Signature Version 4 test suite: get-vanilla and get-vanilla-query.
import "uno:bytes" as bytes
import "uno:time/datetime" as datetime
import "pkg:aws/sigv4" as sigv4
import { type QueryParam, AwsCredentials, QueryParam } from "pkg:aws/sigv4"

function signature(queryParams: List<QueryParam>): String {
  return match sigv4.signRequest(
    method: "GET",
    canonicalUri: "/",
    queryParams: queryParams,
    host: "example.amazonaws.com",
    extraHeaders: [],
    body: bytes.empty,
    region: "us-east-1",
    service: "service",
    credentials: AwsCredentials(
      accessKeyId: "AKIDEXAMPLE",
      secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
      sessionToken: None,
    ),
    timestampEpochSeconds: 1440938160,
  ) {
    Ok(signed) => signed.authorization,
    Err(error) => error.message,
  }
}

let prefix: String = "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature="

export function main(): Int {
  let date = datetime.fromEpochSeconds(seconds: 1440938160)
  if (sigv4.formatAwsAmzDate(dt: date) != "20150830T123600Z" || sigv4.formatAwsDateStamp(dt: date) != "20150830") {
    return 1
  }
  if (signature(queryParams: []) != prefix + "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31") {
    return 2
  }
  let query = [QueryParam(key: "Param2", value: "value2"), QueryParam(key: "Param1", value: "value1")]
  if (signature(queryParams: query) != prefix + "b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500") {
    return 3
  }
  return 0
}
