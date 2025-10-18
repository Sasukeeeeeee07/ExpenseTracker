// lib/html_stub.dart
// lib/html_stub.dart

class Blob {
  Blob(dynamic bytes, dynamic mimeType);
}

class AnchorElement {
  AnchorElement({dynamic href, dynamic download});
  void click() {}
}

class Url {
  static String createObjectUrlFromBlob(dynamic blob) => '';
  static void revokeObjectUrl(dynamic url) {}
}
// ...
// ... (Blob, AnchorElement, Url classes defined above)

// Define a class that holds the 'constructors' (methods) for the HTML elements
class HtmlStub {
  // Use 'dynamic' as the return type to avoid the 'isn't a type' error.
  // The method name can match the class name, allowing it to act like a constructor.
  dynamic Blob(dynamic bytes, dynamic mimeType) => Blob(bytes, mimeType);

  dynamic AnchorElement({dynamic href, dynamic download}) => AnchorElement(href: href, download: download);

  // Use a getter for Url to return the Url class (which holds static methods).
  // This avoids the "Can't access 'this' in a field initializer" error.
  Type get Url => Url; // Returns the class 'Url'
}

// Define the 'html' getter to return an instance of the stub
final HtmlStub html = HtmlStub();