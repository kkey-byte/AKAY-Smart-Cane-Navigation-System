class DestinationRequest {
  const DestinationRequest({
    required this.id,
    required this.caregiverName,
    required this.destinationName,
    required this.address,
    required this.status,
    required this.isRead,
  });

  factory DestinationRequest.fromJson(Map<String, dynamic> json) {
    final destination = json['destination'] as Map;
    return DestinationRequest(
      id: json['id'] as String,
      caregiverName: json['caregiverName'] as String,
      destinationName: destination['name'] as String,
      address: destination['address'] as String,
      status: json['status'] as String,
      isRead: json['isRead'] == true,
    );
  }

  final String id;
  final String caregiverName;
  final String destinationName;
  final String address;
  final String status;
  final bool isRead;

  bool get isPending => status == 'pending';
}
