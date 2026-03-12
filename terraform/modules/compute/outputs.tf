output "api_gateway_url"          { value = aws_apigatewayv2_stage.default.invoke_url }
output "api_gateway_id"           { value = aws_apigatewayv2_api.main.id }
output "lambda_function_name"     { value = aws_lambda_function.api_handler.function_name }
output "lambda_function_arn"      { value = aws_lambda_function.api_handler.arn }
output "lambda_security_group_id" { value = aws_security_group.lambda.id }
output "artifact_bucket_name"     { value = aws_s3_bucket.artifacts.id }
