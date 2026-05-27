import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;

class ApiService {
  // If running as a Windows Desktop app, use localhost.
  // NOTE: If testing on an Android Emulator later, change this to '10.0.2.2'
  static String get baseUrl {
    if (kIsWeb) {
      return 'http://localhost:8000';
    }

    if (defaultTargetPlatform == TargetPlatform.android) {
      return 'http://10.0.2.2:8000';
    }

    return 'http://localhost:8000';
  }

  // 1. Send Text to Local Llama 3
  static Future<String> sendText(String prompt) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/chat'),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({"prompt": prompt}),
          )
          .timeout(const Duration(seconds: 220));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);

        return data['ai_response']?.toString() ?? "No response from AI";
      } else {
        return _serverError(response);
      }
    } catch (e) {
      return "Connection Error: $e";
    }
  }

  static http.Client? _streamingClient;

  static void cancelStream() {
    if (_streamingClient != null) {
      _streamingClient!.close();
      _streamingClient = null;
    }
  }

  static Future<String> sendTextStream(
    String prompt,
    void Function(String chunk) onChunk,
  ) async {
    cancelStream();
    _streamingClient = http.Client();
    final buffer = StringBuffer();

    try {
      final request = http.Request('POST', Uri.parse('$baseUrl/chat/stream'));
      request.headers["Content-Type"] = "application/json";
      request.body = jsonEncode({"prompt": prompt});

      final response = await _streamingClient!
          .send(request)
          .timeout(const Duration(seconds: 220));
      if (response.statusCode != 200) {
        final body = await response.stream.bytesToString();
        return body.isEmpty ? "Server Error: ${response.statusCode}" : body;
      }

      await for (final chunk in response.stream.transform(utf8.decoder)) {
        buffer.write(chunk);
        onChunk(chunk);
      }

      return buffer.toString().trim();
    } catch (e) {
      final errorStr = e.toString().toLowerCase();
      if (errorStr.contains('closed') || errorStr.contains('cancelled') || errorStr.contains('connection aborted') || errorStr.contains('aborttrigger') || errorStr.contains('aborted')) {
        final msg = "\n[Generation Stopped]";
        if (buffer.isEmpty) onChunk(msg);
        return buffer.toString().trim() + msg;
      }
      final error = "Connection Error: $e";
      if (buffer.isEmpty) {
        onChunk(error);
      }
      return buffer.isEmpty ? error : buffer.toString().trim();
    } finally {
      cancelStream();
    }
  }

  // 2. Send Image + Text to OpenRouter
  static Future<String> sendImage(String prompt, String imagePath, {Uint8List? imageBytes}) async {
    try {
      var request = http.MultipartRequest('POST', Uri.parse('$baseUrl/vision'));

      request.fields['prompt'] = prompt.isEmpty
          ? "What is in this image?"
          : prompt;

      if (kIsWeb && imageBytes != null) {
        request.files.add(http.MultipartFile.fromBytes('image', imageBytes, filename: 'image.jpg'));
      } else {
        request.files.add(await http.MultipartFile.fromPath('image', imagePath));
      }

      var streamedResponse = await request.send().timeout(
        const Duration(seconds: 220),
      );
      var response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return data['ai_response']?.toString() ?? "No response from AI";
      } else {
        return _serverError(response);
      }
    } catch (e) {
      return "Connection Error: Failed to upload image. Details: $e";
    }
  }

  static Future<String> sendFile(String prompt, PlatformFile file) async {
    try {
      var request = http.MultipartRequest('POST', Uri.parse('$baseUrl/file'));
      request.fields['prompt'] = prompt;

      if (kIsWeb && file.bytes != null) {
        request.files.add(
          http.MultipartFile.fromBytes(
            'file',
            file.bytes!,
            filename: file.name,
          ),
        );
      } else if (!kIsWeb && file.path != null && file.path!.isNotEmpty) {
        request.files.add(
          await http.MultipartFile.fromPath(
            'file',
            file.path!,
            filename: file.name,
          ),
        );
      } else if (file.bytes != null) {
        request.files.add(
          http.MultipartFile.fromBytes(
            'file',
            file.bytes!,
            filename: file.name,
          ),
        );
      } else {
        return "Could not read the selected file.";
      }

      var streamedResponse = await request.send().timeout(
        const Duration(seconds: 220),
      );
      var response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return data['ai_response']?.toString() ?? "No response from AI";
      } else {
        return _serverError(response);
      }
    } catch (e) {
      return "Connection Error: Failed to upload file. Details: $e";
    }
  }

  // 3. Scrape and Export method
  static Future<Map<String, dynamic>> scrapeAndExport({
    String? url,
    PlatformFile? file,
    required String prompt,
    required String outputFormat,
  }) async {
    try {
      var request = http.MultipartRequest('POST', Uri.parse('$baseUrl/api/scrape-export'));
      request.fields['prompt'] = prompt;
      request.fields['output_format'] = outputFormat;
      if (url != null && url.isNotEmpty) {
        request.fields['url'] = url;
      }

      if (file != null) {
        if (kIsWeb && file.bytes != null) {
          request.files.add(
            http.MultipartFile.fromBytes(
              'file',
              file.bytes!,
              filename: file.name,
            ),
          );
        } else if (!kIsWeb && file.path != null && file.path!.isNotEmpty) {
          request.files.add(
            await http.MultipartFile.fromPath(
              'file',
              file.path!,
              filename: file.name,
            ),
          );
        } else if (file.bytes != null) {
          request.files.add(
            http.MultipartFile.fromBytes(
              'file',
              file.bytes!,
              filename: file.name,
            ),
          );
        } else {
          return {"error": "Could not read the selected file."};
        }
      }

      var streamedResponse = await request.send().timeout(
        const Duration(seconds: 220),
      );
      var response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        final contentType = response.headers['content-type'] ?? '';
        if (contentType.contains('application/json')) {
          final data = jsonDecode(response.body);
          if (data['error'] != null) {
            return {"error": data['error'].toString()};
          }
        }
        
        String filename = 'extracted_data';
        final contentDisposition = response.headers['content-disposition'];
        if (contentDisposition != null) {
          final regExp = RegExp(r'filename="?([^"]+)"?');
          final match = regExp.firstMatch(contentDisposition);
          if (match != null && match.groupCount >= 1) {
            filename = match.group(1)!;
          }
        } else {
          final ext = outputFormat == 'excel' ? 'xlsx' : (outputFormat == 'word' ? 'docx' : outputFormat);
          filename = 'extracted_data.$ext';
        }

        return {
          "bytes": response.bodyBytes,
          "filename": filename,
        };
      } else {
        try {
          final data = jsonDecode(response.body);
          return {"error": data['error']?.toString() ?? data['ai_response']?.toString() ?? "Server Error: ${response.statusCode}"};
        } catch (_) {
          return {"error": "Server Error: ${response.statusCode}"};
        }
      }
    } catch (e) {
      return {"error": "Connection Error: Failed to perform scrape & export. Details: $e"};
    }
  }

  static String _serverError(http.Response response) {
    try {
      final data = jsonDecode(response.body);
      return data['ai_response']?.toString() ??
          data['error']?.toString() ??
          "Server Error: ${response.statusCode}";
    } catch (_) {
      return "Server Error: ${response.statusCode}";
    }
  }
}
