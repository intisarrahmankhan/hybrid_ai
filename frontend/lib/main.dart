import 'dart:io' as io;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'api_service.dart';


void main() {
  runApp(const HybridAiApp());
}

class HybridAiApp extends StatelessWidget {
  const HybridAiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'BD_AI',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF030712), // bg-deep
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF7C3AED), // primary purple
          brightness: Brightness.dark,
        ),
      ),
      home: const ChatScreen(),
    );
  }
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  String _activeScreen = 'chat';
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _focusNode;
  final List<Map<String, dynamic>> _messages = [];
  bool _isLoading = false;

  Uint8List? _pendingImageBytes;
  PlatformFile? _pendingFile;
  String? _pendingFileName;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent) {
          final isCmdOrCtrl = HardwareKeyboard.instance.logicalKeysPressed.contains(LogicalKeyboardKey.controlLeft) ||
              HardwareKeyboard.instance.logicalKeysPressed.contains(LogicalKeyboardKey.controlRight) ||
              HardwareKeyboard.instance.logicalKeysPressed.contains(LogicalKeyboardKey.metaLeft) ||
              HardwareKeyboard.instance.logicalKeysPressed.contains(LogicalKeyboardKey.metaRight);
              
          if (isCmdOrCtrl && event.logicalKey == LogicalKeyboardKey.keyV) {
            _handlePaste();
            return KeyEventResult.ignored; // Let the textfield handle actual text pasting natively
          }

          if (event.logicalKey == LogicalKeyboardKey.enter) {
            if (HardwareKeyboard.instance.logicalKeysPressed.contains(LogicalKeyboardKey.shiftLeft) ||
                HardwareKeyboard.instance.logicalKeysPressed.contains(LogicalKeyboardKey.shiftRight)) {
              return KeyEventResult.ignored; // Allow newline
            } else {
              if (!_isLoading) {
                Future.delayed(Duration.zero, _sendMessage);
              }
              return KeyEventResult.handled; // Prevent newline and submit
            }
          }
        }
        return KeyEventResult.ignored;
      },
    );
  }

  void _clearPending() {
    setState(() {
      _pendingImageBytes = null;
      _pendingFile = null;
      _pendingFileName = null;
    });
  }

  Future<void> _handlePaste() async {
    final clipboard = SystemClipboard.instance;
    if (clipboard == null) return;

    final reader = await clipboard.read();
    
    if (reader.canProvide(Formats.png)) {
      reader.getFile(Formats.png, (file) async {
        final stream = file.getStream();
        final bytes = await stream.expand((b) => b).toList();
        if (mounted) {
          setState(() {
            _pendingImageBytes = Uint8List.fromList(bytes);
            _pendingFileName = "pasted_image.png";
            _pendingFile = null;
          });
        }
      });
    } else if (reader.canProvide(Formats.jpeg)) {
      reader.getFile(Formats.jpeg, (file) async {
        final stream = file.getStream();
        final bytes = await stream.expand((b) => b).toList();
        if (mounted) {
          setState(() {
            _pendingImageBytes = Uint8List.fromList(bytes);
            _pendingFileName = "pasted_image.jpg";
            _pendingFile = null;
          });
        }
      });
    }
  }

  void _stopGeneration() {
    ApiService.cancelStream();
    setState(() {
      _isLoading = false;
    });
  }

  Future<void> _sendMessage() async {
    final text = _controller.text.trim();
    if (text.isEmpty && _pendingImageBytes == null && _pendingFile == null) return;

    final hasImage = _pendingImageBytes != null;
    final hasFile = _pendingFile != null;
    final fileName = _pendingFileName;
    final imgBytes = _pendingImageBytes;
    final pFile = _pendingFile;

    // Clear UI state immediately
    _controller.clear();
    _clearPending();

    final aiIndex = _messages.length + 1;
    setState(() {
      final attachment = hasImage ? {"type": "image", "name": fileName ?? "image.png"} 
                         : hasFile ? {"type": "file", "name": fileName ?? "document"} : null;
                         
      _messages.add({
        "role": "user", 
        "content": text, 
        if (attachment != null) "attachment": attachment
      });
      _messages.add({"role": "ai", "content": ""});
      _isLoading = true;
    });
    _scrollToBottom();

    if (hasImage) {
      final aiResponse = await ApiService.sendImage(text, "", imageBytes: imgBytes);
      if (!mounted) return;
      setState(() {
        _messages[aiIndex]["content"] = aiResponse;
        _isLoading = false;
      });
    } else if (hasFile) {
      final aiResponse = await ApiService.sendFile(text, pFile!);
      if (!mounted) return;
      setState(() {
        _messages[aiIndex]["content"] = aiResponse;
        _isLoading = false;
      });
    } else {
      final response = await ApiService.sendTextStream(text, (chunk) {
        if (!mounted) return;
        setState(() {
          _messages[aiIndex]["content"] = (_messages[aiIndex]["content"] ?? "") + chunk;
        });
        _scrollToBottom();
      });
      if (!mounted) return;
      setState(() {
        if ((_messages[aiIndex]["content"] ?? "").trim().isEmpty) {
          _messages[aiIndex]["content"] = response;
        }
        _isLoading = false;
      });
    }
    _scrollToBottom();
  }

  Future<void> _pickImage() async {
    final picker = ImagePicker();
    final image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;
    
    final bytes = await image.readAsBytes();
    setState(() {
      _pendingImageBytes = bytes;
      _pendingFileName = image.name;
      _pendingFile = null;
    });
  }

  Future<void> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'txt', 'md', 'csv', 'json', 'docx'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    setState(() {
      _pendingFile = result.files.single;
      _pendingFileName = result.files.single.name;
      _pendingImageBytes = null;
    });
  }

  void _copyMessage(String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Copied to clipboard'), duration: Duration(seconds: 2)),
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _showScraperDialog() {
    showDialog(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black.withOpacity(0.7),
      builder: (context) => Dialog(
        backgroundColor: const Color(0xFF0F172A),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withOpacity(0.08)),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: const SizedBox(
              width: 800,
              height: 700,
              child: _ScraperScreen(isDialog: true),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF030712), // bg-deep
      body: Row(
        children: [
          _Sidebar(
            onNewChat: () {
              setState(() {
                _messages.clear();
                _clearPending();
              });
            },
          ),
          Expanded(
            child: Container(
              color: const Color(0xFF0F172A), // bg-surface
              child: SafeArea(
                child: Stack(
                  children: [
                    Column(
                      children: [
                        const _Header(),
                        Expanded(
                          child: _messages.isEmpty
                              ? _EmptyState(onScrapeTap: _showScraperDialog)
                              : _MessageList(
                                  controller: _scrollController,
                                  messages: _messages,
                                  isLoading: _isLoading,
                                  onCopy: _copyMessage,
                                ),
                        ),
                        // Space for the floating composer
                        const SizedBox(height: 140),
                      ],
                    ),
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: _Composer(
                        controller: _controller,
                        focusNode: _focusNode,
                        isLoading: _isLoading,
                        onSend: _sendMessage,
                        onStop: _stopGeneration,
                        onImage: _pickImage,
                        onFile: _pickFile,
                        onScrape: _showScraperDialog,
                        pendingFileName: _pendingFileName,
                        pendingImageBytes: _pendingImageBytes,
                        onClearPending: _clearPending,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  final VoidCallback onNewChat;

  const _Sidebar({
    required this.onNewChat,
  });

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.of(context).size.width > 600;
    if (!isWide) return const SizedBox.shrink();

    return Container(
      width: 260,
      color: const Color(0xFF030712),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0),
            child: ElevatedButton.icon(
              onPressed: onNewChat,
              icon: const Icon(Icons.add, size: 18),
              label: const Text("New Chat"),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF7C3AED),
                foregroundColor: Colors.white,
                minimumSize: const Size(double.infinity, 48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(color: Colors.white.withOpacity(0.1), shape: BoxShape.circle),
                  child: const Center(
                    child: Text(
                      "IK",
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                const Text("Intisar_Khan", style: TextStyle(color: Colors.white, fontWeight: FontWeight.w500)),
              ],
            ),
          )
        ],
      ),
    );
  }
}


class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.white.withOpacity(0.05))),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            'BD_AI',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5,
              color: Colors.white,
            ),
          ),
          Row(
            children: [
              IconButton(
                icon: const Icon(Icons.settings_outlined, color: Colors.white54, size: 20),
                onPressed: () {},
              ),
            ],
          )
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback onScrapeTap;
  const _EmptyState({required this.onScrapeTap});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.03),
                border: Border.all(color: Colors.white.withOpacity(0.08)),
                borderRadius: BorderRadius.circular(24),
              ),
              child: const Icon(Icons.auto_awesome, size: 48, color: Color(0xFF7C3AED)),
            ),
            const SizedBox(height: 24),
            const Text(
              'How can I help you today?',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: Colors.white),
            ),
            const SizedBox(height: 12),
            Text(
              'Upload documents, ask questions, or search the web.\nI\'m connected to your local and cloud infrastructure.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: Colors.white.withOpacity(0.5), height: 1.5),
            ),
            const SizedBox(height: 32),
            Container(
              constraints: const BoxConstraints(maxWidth: 500),
              child: InkWell(
                onTap: onScrapeTap,
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF030712).withOpacity(0.5),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: const Color(0xFF7C3AED).withOpacity(0.2)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF7C3AED).withOpacity(0.1),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.rocket_launch, color: Color(0xFF7C3AED), size: 24),
                      ),
                      const SizedBox(width: 16),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'AI Data Scraper & Parser',
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white),
                            ),
                            SizedBox(height: 4),
                            Text(
                              'Scrape website content or parse documents (PDF, Excel, CSV, Word) and export formats.',
                              style: TextStyle(fontSize: 11, color: Colors.white38),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios, color: Colors.white30, size: 14),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageList extends StatelessWidget {
  final ScrollController controller;
  final List<Map<String, dynamic>> messages;
  final bool isLoading;
  final void Function(String text) onCopy;

  const _MessageList({
    required this.controller,
    required this.messages,
    required this.isLoading,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
      itemCount: messages.length,
      itemBuilder: (context, index) {
        final msg = messages[index];
        final isUser = msg["role"] == "user";
        final content = msg["content"] ?? "";
        final waiting = !isUser && content.isEmpty && isLoading;
        final attachment = msg["attachment"];

        if (isUser) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (attachment != null) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.05),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white.withOpacity(0.1)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          attachment["type"] == "image" ? Icons.image : Icons.insert_drive_file,
                          size: 16,
                          color: const Color(0xFF7C3AED),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          attachment["name"],
                          style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.7)),
                        ),
                      ],
                    ),
                  ),
                ],
                if (content.isNotEmpty)
                  Container(
                    constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.05),
                      border: Border.all(color: Colors.white.withOpacity(0.1)),
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(20),
                        topRight: Radius.circular(20),
                        bottomLeft: Radius.circular(20),
                        bottomRight: Radius.circular(4),
                      ),
                    ),
                    child: SelectableText(
                      content,
                      style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.5),
                    ),
                  ),
                const SizedBox(height: 8),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Delivered', style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.4))),
                    const SizedBox(width: 6),
                    Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.1),
                        shape: BoxShape.circle,
                      ),
                      child: const Center(
                        child: Text('U', style: TextStyle(fontSize: 8, fontWeight: FontWeight.bold, color: Colors.white)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        } else {
          return Padding(
            padding: const EdgeInsets.only(bottom: 48),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: const Color(0xFF7C3AED),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Icon(Icons.auto_awesome, color: Colors.white, size: 14),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'BD_AI',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                        color: Colors.white.withOpacity(0.5),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (waiting)
                  Row(
                    children: [
                      const SizedBox(
                        width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF7C3AED)),
                      ),
                      const SizedBox(width: 8),
                      Text('Thinking...', style: TextStyle(color: const Color(0xFF7C3AED).withOpacity(0.8), fontSize: 14)),
                    ],
                  )
                else
                  SelectableText(
                    content,
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.9),
                      fontSize: 15,
                      height: 1.6,
                    ),
                  ),
                if (!waiting && content.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () => onCopy(content),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.copy, size: 14, color: Colors.white.withOpacity(0.5)),
                        const SizedBox(width: 6),
                        Text('Copy', style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.5))),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          );
        }
      },
    );
  }
}

class _Composer extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool isLoading;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoidCallback onImage;
  final VoidCallback onFile;
  final VoidCallback onScrape;
  
  final String? pendingFileName;
  final Uint8List? pendingImageBytes;
  final VoidCallback onClearPending;

  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.isLoading,
    required this.onSend,
    required this.onStop,
    required this.onImage,
    required this.onFile,
    required this.onScrape,
    required this.pendingFileName,
    required this.pendingImageBytes,
    required this.onClearPending,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            const Color(0xFF0F172A),
            const Color(0xFF0F172A).withOpacity(0.0),
          ],
          stops: const [0.7, 1.0],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (pendingFileName != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8, left: 16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white.withOpacity(0.1)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          pendingImageBytes != null ? Icons.image : Icons.insert_drive_file,
                          size: 16,
                          color: const Color(0xFF7C3AED),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          pendingFileName!,
                          style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.8)),
                        ),
                        const SizedBox(width: 12),
                        InkWell(
                          onTap: onClearPending,
                          child: Icon(Icons.close, size: 16, color: Colors.white.withOpacity(0.5)),
                        ),
                      ],
                    ),
                  ),
                ),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF030712), // bg-elevated/deep
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white.withOpacity(0.1)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.2),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    PopupMenuButton<String>(
                      tooltip: 'Attach file',
                      enabled: !isLoading,
                      color: const Color(0xFF1E293B),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      icon: Icon(Icons.attach_file, color: Colors.white.withOpacity(0.5), size: 22),
                      onSelected: (value) {
                        if (value == 'image') onImage();
                        if (value == 'file') onFile();
                        if (value == 'scrape') onScrape();
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'image',
                          child: Row(
                            children: [
                              const Icon(Icons.image, color: Colors.white70, size: 20),
                              const SizedBox(width: 12),
                              const Text('Upload Image', style: TextStyle(color: Colors.white)),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'file',
                          child: Row(
                            children: [
                              const Icon(Icons.insert_drive_file, color: Colors.white70, size: 20),
                              const SizedBox(width: 12),
                              const Text('Upload Document', style: TextStyle(color: Colors.white)),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'scrape',
                          child: Row(
                            children: [
                              const Icon(Icons.rocket_launch, color: Color(0xFF7C3AED), size: 20),
                              const SizedBox(width: 12),
                              const Text('AI Scraper & Exporter', style: TextStyle(color: Colors.white)),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: TextField(
                        controller: controller,
                        focusNode: focusNode,
                        style: const TextStyle(color: Colors.white, fontSize: 15),
                        minLines: 1,
                        maxLines: 5,
                        textInputAction: TextInputAction.newline,
                        keyboardType: TextInputType.multiline,
                        decoration: InputDecoration(
                          hintText: 'Ask anything or search the web...',
                          hintStyle: TextStyle(color: Colors.white.withOpacity(0.3)),
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      margin: const EdgeInsets.only(bottom: 2, right: 2),
                      decoration: BoxDecoration(
                        color: isLoading ? Colors.redAccent.withOpacity(0.1) : Colors.white,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: IconButton(
                        icon: isLoading
                            ? const Icon(Icons.stop, color: Colors.redAccent, size: 20)
                            : const Icon(Icons.arrow_upward, color: Color(0xFF030712), size: 20),
                        onPressed: isLoading ? onStop : onSend,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('Llama 3.1 70B', style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.4))),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Container(width: 1, height: 8, color: Colors.white.withOpacity(0.1)),
                  ),
                  Text('Vision v2.0', style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.4))),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Container(width: 1, height: 8, color: Colors.white.withOpacity(0.1)),
                  ),
                  Text('Deep Search Enabled', style: TextStyle(fontSize: 10, color: Colors.white.withOpacity(0.4))),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScraperScreen extends StatefulWidget {
  final bool isDialog;
  const _ScraperScreen({this.isDialog = false});

  @override
  State<_ScraperScreen> createState() => _ScraperScreenState();
}

class _ScraperScreenState extends State<_ScraperScreen> {
  final TextEditingController _promptController = TextEditingController();
  final TextEditingController _urlController = TextEditingController();

  String _sourceType = 'url'; // 'url' or 'file'
  PlatformFile? _selectedFile;
  String _outputFormat = 'excel'; // 'excel', 'word', 'csv', 'pdf'
  bool _isProcessing = false;
  String _statusMessage = '';

  Map<String, dynamic>? _lastResult;

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'docx', 'xlsx', 'xls', 'csv', 'txt'],
        withData: true,
      );
      if (!mounted) return;
      if (result != null && result.files.isNotEmpty) {
        setState(() {
          _selectedFile = result.files.single;
          _lastResult = null;
        });
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to pick file: $e')),
      );
    }
  }

  void _clearFile() {
    setState(() {
      _selectedFile = null;
    });
  }

  Future<void> _processScrape() async {
    final prompt = _promptController.text.trim();
    if (prompt.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter extraction instructions')),
      );
      return;
    }

    if (_sourceType == 'url' && _urlController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a website URL')),
      );
      return;
    }

    if (_sourceType == 'file' && _selectedFile == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please upload a source file')),
      );
      return;
    }

    setState(() {
      _isProcessing = true;
      _statusMessage = _sourceType == 'url' ? 'Scraping website content...' : 'Extracting document text...';
      _lastResult = null;
    });

    await Future.delayed(const Duration(milliseconds: 800));
    if (!mounted) return;
    setState(() {
      _statusMessage = 'Analyzing structure & fields...';
    });

    await Future.delayed(const Duration(milliseconds: 800));
    if (!mounted) return;
    setState(() {
      _statusMessage = 'Extracting and structuring with AI...';
    });

    final res = await ApiService.scrapeAndExport(
      url: _sourceType == 'url' ? _urlController.text.trim() : null,
      file: _sourceType == 'file' ? _selectedFile : null,
      prompt: prompt,
      outputFormat: _outputFormat,
    );

    if (!mounted) return;

    setState(() {
      _isProcessing = false;
      _lastResult = res;
    });
  }

  Future<void> _saveFile() async {
    if (_lastResult == null || _lastResult!['bytes'] == null) return;

    final bytes = _lastResult!['bytes'] as Uint8List;
    final filename = _lastResult!['filename'] as String;

    try {
      if (kIsWeb) {
        await FilePicker.platform.saveFile(
          fileName: filename,
          bytes: bytes,
        );
      } else {
        String? outputFile = await FilePicker.platform.saveFile(
          dialogTitle: 'Save extracted file',
          fileName: filename,
        );
        if (outputFile != null) {
          final ioFile = io.File(outputFile);
          await ioFile.writeAsBytes(bytes);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('File saved successfully to ${ioFile.path}')),
            );
          }
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save file: $e')),
      );
    }
  }

  void _fillPrompt(String text) {
    setState(() {
      _promptController.text = text;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: Colors.white.withOpacity(0.05))),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF7C3AED).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.analytics_outlined, color: Color(0xFF7C3AED), size: 20),
                  ),
                  const SizedBox(width: 12),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'AI Scraper & Document Parser',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                      ),
                      Text(
                        'Extract and structure data into clean report formats',
                        style: TextStyle(fontSize: 11, color: Colors.white30),
                      ),
                    ],
                  ),
                ],
              ),
              if (widget.isDialog)
                IconButton(
                  icon: const Icon(Icons.close, color: Colors.white30),
                  onPressed: () => Navigator.of(context).pop(),
                ),
            ],
          ),
        ),

        // Body scroll
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 800),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Source Card
                    _buildSectionCard(
                      title: "1. Select Source",
                      icon: Icons.source,
                      child: Column(
                        children: [
                          // Toggle tabs
                          Row(
                            children: [
                              Expanded(
                                child: _buildToggleTab(
                                  label: "Website URL",
                                  icon: Icons.language,
                                  isActive: _sourceType == 'url',
                                  onTap: () => setState(() => _sourceType = 'url'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _buildToggleTab(
                                  label: "Upload Document",
                                  icon: Icons.upload_file,
                                  isActive: _sourceType == 'file',
                                  onTap: () => setState(() => _sourceType = 'file'),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          // Content based on toggle
                          if (_sourceType == 'url')
                            TextField(
                              controller: _urlController,
                              style: const TextStyle(color: Colors.white, fontSize: 14),
                              decoration: InputDecoration(
                                prefixIcon: const Icon(Icons.link, color: Color(0xFF7C3AED)),
                                hintText: "Enter webpage URL (e.g., https://example.com/data)",
                                hintStyle: TextStyle(color: Colors.white.withOpacity(0.3)),
                                filled: true,
                                fillColor: const Color(0xFF030712),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide(color: Colors.white.withOpacity(0.1)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide(color: Colors.white.withOpacity(0.05)),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: const BorderSide(color: Color(0xFF7C3AED)),
                                ),
                              ),
                            )
                          else
                            _selectedFile != null
                                ? Container(
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF030712),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: const Color(0xFF7C3AED).withOpacity(0.3)),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(Icons.insert_drive_file, color: Color(0xFF7C3AED), size: 24),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                _selectedFile!.name,
                                                style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                              Text(
                                                '${(_selectedFile!.size / 1024).toStringAsFixed(1)} KB',
                                                style: TextStyle(color: Colors.white.withOpacity(0.4), fontSize: 11),
                                              ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.close, color: Colors.redAccent, size: 20),
                                          onPressed: _clearFile,
                                        ),
                                      ],
                                    ),
                                  )
                                : InkWell(
                                    onTap: _pickFile,
                                    borderRadius: BorderRadius.circular(12),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(vertical: 24),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF030712),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(color: Colors.white.withOpacity(0.08)),
                                      ),
                                      child: Column(
                                        children: [
                                          Icon(Icons.cloud_upload_outlined, color: Colors.white.withOpacity(0.3), size: 36),
                                          const SizedBox(height: 8),
                                          const Text(
                                            'Select Source Document',
                                            style: TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w500),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            'Supports PDF, Word, Excel, CSV, Text',
                                            style: TextStyle(color: Colors.white.withOpacity(0.3), fontSize: 11),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Prompt Card
                    _buildSectionCard(
                      title: "2. Structure & Extraction Instructions",
                      icon: Icons.schema,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: _promptController,
                            maxLines: 4,
                            minLines: 2,
                            style: const TextStyle(color: Colors.white, fontSize: 14),
                            decoration: InputDecoration(
                              hintText: "Specify columns, fields, or parsing instructions (e.g., 'Extract table of all product models, processors, batteries, and prices')",
                              hintStyle: TextStyle(color: Colors.white.withOpacity(0.3)),
                              filled: true,
                              fillColor: const Color(0xFF030712),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(color: Colors.white.withOpacity(0.1)),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(color: Colors.white.withOpacity(0.05)),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: const BorderSide(color: Color(0xFF7C3AED)),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            "Quick Presets:",
                            style: TextStyle(color: Colors.white30, fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _buildPresetChip("Extract all tables to Excel", "Extract all tables present in the source into clean tabular rows."),
                              _buildPresetChip("Extract Contact Details", "Extract all names, roles, emails, phone numbers, and company names."),
                              _buildPresetChip("Summarize Key Metrics", "Create a structured breakdown highlighting all key performance metrics, dates, and numbers."),
                              _buildPresetChip("Parse QA / FAQ List", "Extract all questions and answers into a structured format."),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Output Format Selection
                    _buildSectionCard(
                      title: "3. Choose Output Format",
                      icon: Icons.insert_drive_file,
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: _buildFormatCard(
                                  label: "Excel Spreadsheet",
                                  extension: ".xlsx",
                                  icon: Icons.grid_on,
                                  isActive: _outputFormat == 'excel',
                                  onTap: () => setState(() => _outputFormat = 'excel'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _buildFormatCard(
                                  label: "Word Document",
                                  extension: ".docx",
                                  icon: Icons.article,
                                  isActive: _outputFormat == 'word',
                                  onTap: () => setState(() => _outputFormat = 'word'),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: _buildFormatCard(
                                  label: "CSV Sheet",
                                  extension: ".csv",
                                  icon: Icons.table_rows,
                                  isActive: _outputFormat == 'csv',
                                  onTap: () => setState(() => _outputFormat = 'csv'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _buildFormatCard(
                                  label: "PDF Document",
                                  extension: ".pdf",
                                  icon: Icons.picture_as_pdf,
                                  isActive: _outputFormat == 'pdf',
                                  onTap: () => setState(() => _outputFormat = 'pdf'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 32),

                    // Submit area
                    if (_isProcessing)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: const Color(0xFF030712),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.white.withOpacity(0.05)),
                        ),
                        child: Column(
                          children: [
                            const CircularProgressIndicator(color: Color(0xFF7C3AED)),
                            const SizedBox(height: 16),
                            Text(
                              _statusMessage,
                              style: const TextStyle(color: Colors.white70, fontSize: 14),
                            ),
                          ],
                        ),
                      )
                    else
                      ElevatedButton.icon(
                        onPressed: _processScrape,
                        icon: const Icon(Icons.rocket_launch, size: 20),
                        label: const Text("Extract & Export Data", style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF7C3AED),
                          foregroundColor: Colors.white,
                          minimumSize: const Size(double.infinity, 56),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                      ),

                    // Result card
                    if (!_isProcessing && _lastResult != null) ...[
                      const SizedBox(height: 24),
                      if (_lastResult!['error'] != null)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.redAccent.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.redAccent.withOpacity(0.3)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.error_outline, color: Colors.redAccent),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  _lastResult!['error'].toString(),
                                  style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            color: Colors.green.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: Colors.green.withOpacity(0.3)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.check_circle_outline, color: Colors.green, size: 24),
                                  const SizedBox(width: 12),
                                  const Expanded(
                                    child: Text(
                                      "Extraction Complete!",
                                      style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Text(
                                "AI structured data successfully exported into selected format.",
                                style: TextStyle(color: Colors.white.withOpacity(0.6), fontSize: 13),
                              ),
                              const SizedBox(height: 16),
                              ElevatedButton.icon(
                                onPressed: _saveFile,
                                icon: const Icon(Icons.download),
                                label: Text("Download ${_lastResult!['filename']}"),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.green,
                                  foregroundColor: Colors.white,
                                  minimumSize: const Size(double.infinity, 48),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    const SizedBox(height: 48),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSectionCard({required String title, required IconData icon, required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF030712).withOpacity(0.5),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withOpacity(0.05)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Colors.white30, size: 18),
              const SizedBox(width: 8),
              Text(
                title,
                style: const TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _buildToggleTab({required String label, required IconData icon, required bool isActive, required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: isActive ? const Color(0xFF7C3AED).withOpacity(0.15) : const Color(0xFF030712),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isActive ? const Color(0xFF7C3AED).withOpacity(0.4) : Colors.white.withOpacity(0.05),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: isActive ? const Color(0xFF7C3AED) : Colors.white30, size: 18),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                color: isActive ? Colors.white : Colors.white54,
                fontSize: 13,
                fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFormatCard({
    required String label,
    required String extension,
    required IconData icon,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isActive ? const Color(0xFF7C3AED).withOpacity(0.1) : const Color(0xFF030712),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isActive ? const Color(0xFF7C3AED) : Colors.white.withOpacity(0.05),
            width: isActive ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: isActive ? const Color(0xFF7C3AED).withOpacity(0.2) : Colors.white.withOpacity(0.03),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: isActive ? const Color(0xFF7C3AED) : Colors.white30, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: isActive ? Colors.white : Colors.white70,
                      fontSize: 13,
                      fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
                    ),
                  ),
                  Text(
                    extension,
                    style: TextStyle(color: Colors.white30, fontSize: 11),
                  ),
                ],
              ),
            ),
            if (isActive)
              const Icon(Icons.check_circle, color: Color(0xFF7C3AED), size: 18),
          ],
        ),
      ),
    );
  }

  Widget _buildPresetChip(String label, String fullPrompt) {
    return ActionChip(
      label: Text(label),
      backgroundColor: const Color(0xFF030712),
      side: BorderSide(color: Colors.white.withOpacity(0.05)),
      labelStyle: const TextStyle(color: Colors.white70, fontSize: 12),
      onPressed: () => _fillPrompt(fullPrompt),
    );
  }
}

