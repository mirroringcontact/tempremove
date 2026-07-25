//
//  ViewController.swift
//  JustCamera
//
//  Created by Vitaly Rumyancev on 09/10/2024.
//

import UIKit
import AVFoundation
import ReplayKit

class ViewController: UIViewController {
    
    @IBOutlet weak var videoView: UIView!
    @IBOutlet weak var flipButton: UIButton!
    @IBOutlet weak var recordButton: UIButton!
    @IBOutlet weak var saveVideoIndicatorView: UIActivityIndicatorView!
    var captureSession: AVCaptureSession!
    var previewLayer: AVCaptureVideoPreviewLayer!
    var currentCameraPosition: AVCaptureDevice.Position = .back
    var isRecording = false // Флаг записи экрана
    let sessionQueue = DispatchQueue(label: "camera.session.queue")
    
    override func viewDidLoad() {
        super.viewDidLoad()
        setupCaptureSession()
    }
    
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        
        // Обновляем слой камеры в зависимости от ориентации устройства
        guard let connection = previewLayer.connection else { return }
        
        print(">>> \( UIDevice.current.orientation ), \(AVCaptureDevice.authorizationStatus(for: .video))")
        switch UIDevice.current.orientation {
        case .landscapeLeft:
            connection.videoOrientation = .landscapeRight
        case .landscapeRight:
            connection.videoOrientation = .landscapeRight
        default:
            connection.videoOrientation = .landscapeRight
        }
        
        previewLayer.frame = view.bounds
    }
    
    @IBAction func flipClicked(_ sender: Any) {
        flipCamera()
    }
    
    @IBAction func recordClicked(_ sender: UIButton) {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }
    
    @IBAction func toogleZoomClicked(_ sender: UIButton)  {
           guard let device = camera(for: currentCameraPosition) else { return }
           do {
               try device.lockForConfiguration()
               if sender.isSelected {
                   device.videoZoomFactor = 1.0
               } else {
                   let zoom: CGFloat = min(2.0, device.activeFormat.videoMaxZoomFactor)
                   device.videoZoomFactor = zoom
               }
               sender.isSelected = !sender.isSelected
               device.unlockForConfiguration()
           } catch {
               print("Zoom error: \(error)")
           }
       }
    
    func setupCaptureSession() {
        captureSession = AVCaptureSession()
        
        if captureSession.canSetSessionPreset(.hd4K3840x2160) {
            captureSession.sessionPreset = .hd4K3840x2160
        } else {
            captureSession.sessionPreset = .high
        }
        
        guard let camera = camera(for: currentCameraPosition),
              let input = try? AVCaptureDeviceInput(device: camera),
              captureSession.canAddInput(input) else {
            print("Camera setup failed")
            return
        }
        captureSession.addInput(input)
        
//        guard let microphone = AVCaptureDevice.default(for: .audio),
//              let audioInput = try? AVCaptureDeviceInput(device: microphone),
//              captureSession.canAddInput(audioInput) else {
//            print("No mic")
//            return
//        }
//        captureSession.addInput(audioInput)
        
        
        previewLayer = AVCaptureVideoPreviewLayer(session: captureSession)
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.frame = videoView.bounds
        videoView.layer.addSublayer(previewLayer)
        
        sessionQueue.async {
            self.captureSession.startRunning()
        }
    }
    
    @objc func flipCamera() {
        sessionQueue.async {
            self.captureSession.beginConfiguration()
            
            guard let currentInput = self.captureSession.inputs.first as? AVCaptureDeviceInput else {
                self.captureSession.commitConfiguration()
                return
            }
            
            self.captureSession.removeInput(currentInput)
            
            self.currentCameraPosition = (self.currentCameraPosition == .back) ? .front : .back
            
            guard let newCamera = self.camera(for: self.currentCameraPosition),
                  let newInput = try? AVCaptureDeviceInput(device: newCamera),
                  self.captureSession.canAddInput(newInput) else {
                
                self.captureSession.addInput(currentInput)
                self.captureSession.commitConfiguration()
                return
            }
            
            self.captureSession.addInput(newInput)
            self.captureSession.commitConfiguration()
        }
    }
    
    // Функция для получения камеры в зависимости от позиции
    func camera(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera],
                                                       mediaType: .video,
                                                       position: .unspecified).devices
        return devices.first { $0.position == position }
    }
    
    func startRecording() {
        let recorder = RPScreenRecorder.shared()
        recorder.isMicrophoneEnabled = true
        
        recorder.startRecording { [weak self] error in
            if let error = error {
                print("Failed:", error)
            } else {
                print("Recording started")
                self?.isRecording = true
            }
        }
        
//            recorder.startCapture(handler: { sampleBuffer, type, error in
//
//                if let error = error {
//                    print(error)
//                    return
//                }
//
//                switch type {
//                case .audioMic:
//                    print("MIC BUFFER")
//                    
//                case .video:
//                    print("VIDEO BUFFER")
//                    
//                default:
//                    break
//                }
//
//            }, completionHandler: { error in
//                print("Started:", error as Any)
//            })
    }
    
    func stopRecording() {
        saveVideoIndicatorView.startAnimating()
        let recorder = RPScreenRecorder.shared()
        recorder.stopRecording { [weak self] previewController, error in
            if let error = error {
                print("Failed to stop recording: \(error)")
            } else {
                print("Recording stopped")
                self?.isRecording = false
                if let previewController = previewController {
                    previewController.previewControllerDelegate = self
                    self?.present(previewController, animated: true, completion: nil)
                }
            }
            self?.saveVideoIndicatorView.stopAnimating()
        }
    }
}

// MARK: - RPPreviewViewControllerDelegate
extension ViewController: RPPreviewViewControllerDelegate {
    func previewControllerDidFinish(_ previewController: RPPreviewViewController) {
        dismiss(animated: true, completion: nil)
    }
}
